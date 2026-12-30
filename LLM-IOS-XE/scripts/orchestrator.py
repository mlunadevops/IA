#!/usr/bin/env python3
"""
Generic orchestrator: LLM -> post-processing -> validation -> sink.
It does not depend on GNS3 or Cisco; everything is pluggable.
"""
from __future__ import annotations
import re
import os
import json
import logging
import socket
import subprocess
from dataclasses import dataclass, field
from typing import Callable, Iterable, Protocol, Any

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
log = logging.getLogger("orchestrator")


# ---------- 1. Post-processing ----------
def strip_thought(text: str) -> str:
    """Remove <thought>...</thought> blocks and unclosed <thought>."""
    text = re.sub(r"<thought>.*?</thought>", "", text, flags=re.DOTALL)
    text = re.sub(r"<thought>.*", "", text, flags=re.DOTALL)
    return text.strip()


def strip_code_fences(text: str) -> str:
    """Remove ```...``` if the model wraps the answer in a code block."""
    return re.sub(r"^```[a-zA-Z]*\n?|\n?```$", "", text.strip(), flags=re.DOTALL).strip()


POSTPROCESSORS: list[Callable[[str], str]] = [strip_thought, strip_code_fences]


def postprocess(text: str) -> str:
    for fn in POSTPROCESSORS:
        text = fn(text)
    return text


# ---------- 2. Validators (plugins) ----------
@dataclass
class ValidationResult:
    ok: bool
    errors: list[str] = field(default_factory=list)


class Validator(Protocol):
    name: str
    def validate(self, text: str) -> ValidationResult: ...


class NoopValidator:
    name = "noop"
    def validate(self, text: str) -> ValidationResult:
        return ValidationResult(True)


class RegexRequiredValidator:
    """Require the text to contain certain patterns (useful for tests)."""
    def __init__(self, name: str, required: Iterable[str]):
        self.name = name
        self.required = list(required)

    def validate(self, text: str) -> ValidationResult:
        errors = [f"missing pattern: {p}" for p in self.required if not re.search(p, text)]
        return ValidationResult(not errors, errors)


class WildcardValidator:
    """
    Validate IOS-XE wildcards ONLY in wildcard contexts:
      - permit/deny ... <ip> <wildcard>
      - access-list <n> permit/deny ... <ip> <wildcard>
      - network <ip> <wildcard> area <n>
    Ignores subnet masks (255.x.x.x) in DHCP, NAT pool, interface ip address, etc.
    """
    name = "wildcard"

    CIDR_TO_WILDCARD = {
        24: "0.0.0.255",
        16: "0.0.255.255",
        8:  "0.255.255.255",
        25: "0.0.0.127",
        30: "0.0.0.3",
    }

    # Contexts where the 2nd IP is a wildcard (not a mask)
    WILDCARD_CONTEXTS = [
        re.compile(r"^\s*(?:permit|deny)\s+\w+\s+\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)"),
        re.compile(r"^\s*access-list\s+\d+\s+(?:permit|deny)\s+\w+\s+\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)"),
        re.compile(r"^\s*network\s+\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)\s+area\s+\d+"),
    ]

    def __init__(self, expected_cidr: int | None = None):
        self.expected_cidr = expected_cidr

    def validate(self, text: str) -> ValidationResult:
        errors = []
        for line in text.splitlines():
            for ctx in self.WILDCARD_CONTEXTS:
                m = ctx.search(line)
                if not m:
                    continue
                wc = m.group(1)
                if self.expected_cidr and wc != self.CIDR_TO_WILDCARD.get(self.expected_cidr):
                    errors.append(
                        f"wildcard {wc} does not match /{self.expected_cidr} "
                        f"(expected {self.CIDR_TO_WILDCARD[self.expected_cidr]}): {line.strip()}"
                    )
                break
        return ValidationResult(not errors, errors)


class PlaceholderValidator:
    """Detect placeholders like $1$6666$... or invented hashes."""
    name = "placeholder"
    PATTERNS = [r"\$1\$[0-9a-f]{4}\$", r"6666{4,}", r"CHANGEME", r"<password>"]

    def validate(self, text: str) -> ValidationResult:
        errors = [f"placeholder detected: {p}" for p in self.PATTERNS if re.search(p, text)]
        return ValidationResult(not errors, errors)


class OspfRouterIdValidator:
    """
    Detect the known limitation from the Sentinel-NX model card:
    OSPF router-id emitted under interface (ip ospf <process> router-id <id>)
    instead of under 'router ospf <process>'.
    """
    name = "ospf-router-id"
    PATTERN = re.compile(r"^\s*ip\s+ospf\s+\d+\s+router-id\s+\S+", re.MULTILINE)

    def validate(self, text: str) -> ValidationResult:
        errors = []
        for m in self.PATTERN.finditer(text):
            errors.append(
                f"OSPF router-id emitted under interface: '{m.group(0).strip()}'. "
                "It should be 'router-id <id>' under 'router ospf <process>'."
            )
        return ValidationResult(not errors, errors)


class UnrequestedConfigValidator:
    """
    Detect suspicious commands that were not requested. Configurable with
    a list of forbidden keywords. Useful for catching model hallucinations
    like 'no ip redirects', 'no ip proxy-arp', 'ip access-group', etc.
    """
    name = "unrequested"

    DEFAULT_FORBIDDEN = [
        r"^\s*no\s+ip\s+redirects\b",
        r"^\s*no\s+ip\s+unreachables\b",
        r"^\s*no\s+ip\s+proxy-arp\b",
        r"^\s*ip\s+access-group\b",
        r"^\s*neighbor\s+\d+\.\d+\.\d+\.\d+\s+255\.255\.255\.255",
    ]

    def __init__(self, forbidden: Iterable[str] | None = None):
        self.forbidden = list(forbidden) if forbidden else list(self.DEFAULT_FORBIDDEN)

    def validate(self, text: str) -> ValidationResult:
        errors = []
        for line in text.splitlines():
            for pat in self.forbidden:
                if re.search(pat, line):
                    errors.append(f"suspicious unrequested command: {line.strip()}")
                    break
        return ValidationResult(not errors, errors)


# ---------- 3. LLM Backend (abstract) ----------
class LLMBackend(Protocol):
    def chat(self, prompt: str, **kwargs: Any) -> str: ...


def _detect_lan_ip() -> str | None:
    """Detect the primary LAN IPv4 address of this host."""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.settimeout(0.5)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        if ip and not ip.startswith("127."):
            return ip
    except Exception:
        pass

    try:
        out = subprocess.check_output(
            ["ip", "-4", "route", "show", "default"],
            stderr=subprocess.DEVNULL, text=True, timeout=2,
        )
        for line in out.splitlines():
            parts = line.split()
            if "dev" in parts:
                iface = parts[parts.index("dev") + 1]
                addr = subprocess.check_output(
                    ["ip", "-4", "-o", "addr", "show", "dev", iface, "scope", "global"],
                    stderr=subprocess.DEVNULL, text=True, timeout=2,
                )
                for aline in addr.splitlines():
                    fields = aline.split()
                    if len(fields) >= 4 and "/" in fields[3]:
                        return fields[3].split("/")[0]
    except Exception:
        pass

    try:
        out = subprocess.check_output(
            ["hostname", "-I"], stderr=subprocess.DEVNULL, text=True, timeout=2,
        )
        for token in out.split():
            if "." in token and not token.startswith("127."):
                return token
    except Exception:
        pass

    return None


def _default_ollama_url() -> str:
    """Resolve the Ollama base URL, preferring the host's LAN IP."""
    url = os.environ.get("OLLAMA_URL")
    if url:
        return url.rstrip("/")

    host = os.environ.get("OLLAMA_HOST", "").strip()
    if host:
        if host.startswith("http://") or host.startswith("https://"):
            if "0.0.0.0" in host:
                lan_ip = _detect_lan_ip()
                if lan_ip:
                    return host.replace("0.0.0.0", lan_ip).rstrip("/")
            return host.rstrip("/")
        if host.startswith("0.0.0.0") or host.startswith("[::]"):
            lan_ip = _detect_lan_ip()
            port = host.split(":")[1] if ":" in host else "11434"
            if lan_ip:
                return f"http://{lan_ip}:{port}"
            return f"http://127.0.0.1:{port}"
        return f"http://{host}"

    lan_ip = _detect_lan_ip()
    if lan_ip:
        return f"http://{lan_ip}:11434"
    return "http://127.0.0.1:11434"


class OllamaBackend:
    """Backend for Ollama via OpenAI-compatible API."""
    def __init__(self, url: str | None = None, model: str | None = None, timeout: int = 180):
        self.url = (url or _default_ollama_url()).rstrip("/")
        self.model = model or os.environ.get("OLLAMA_MODEL", "sentinel-strict")
        self.timeout = timeout
        self.last_usage: dict = {}
        log.info("OllamaBackend: url=%s model=%s", self.url, self.model)

    def chat(self, prompt: str, **kwargs: Any) -> str:
        import urllib.request, json as _json
        payload = {
            "model": self.model,
            "messages": [{"role": "user", "content": prompt}],
            "temperature": kwargs.get("temperature", 0.0),
            "max_tokens": kwargs.get("max_tokens", 200),
        }
        req = urllib.request.Request(
            f"{self.url}/v1/chat/completions",
            data=_json.dumps(payload).encode(),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=self.timeout) as resp:
            data = _json.loads(resp.read().decode())
        self.last_usage = data.get("usage", {}) or {}
        return data["choices"][0]["message"]["content"]


# ---------- 4. Sinks (outputs) ----------
class Sink(Protocol):
    def emit(self, text: str, meta: dict) -> None: ...


class ConsoleSink:
    def emit(self, text: str, meta: dict) -> None:
        print(text)


class FileSink:
    def __init__(self, path: str):
        self.path = path
    def emit(self, text: str, meta: dict) -> None:
        with open(self.path, "a", encoding="utf-8") as f:
            f.write(text + "\n")


# ---------- 5. Orchestrator ----------
@dataclass
class Orchestrator:
    backend: LLMBackend
    validators: list[Validator] = field(default_factory=lambda: [NoopValidator()])
    sink: Sink = field(default_factory=ConsoleSink)
    max_retries: int = 1
    last_tokens: int = 0

    def run(self, prompt: str, **kwargs: Any) -> str:
        last_text = ""
        for attempt in range(1, self.max_retries + 2):
            raw = self.backend.chat(prompt, **kwargs)
            self.last_tokens = int(getattr(self.backend, "last_usage", {}).get("total_tokens", 0) or 0)
            clean = postprocess(raw)
            errors = []
            for v in self.validators:
                res = v.validate(clean)
                if not res.ok:
                    errors.extend(f"[{v.name}] {e}" for e in res.errors)
            if not errors:
                self.sink.emit(clean, {"attempt": attempt, "prompt": prompt, "tokens": self.last_tokens})
                return clean
            log.warning("Attempt %d failed validation: %s", attempt, errors)
            prompt = (
                f"{prompt}\n\nYour previous answer had these errors:\n"
                + "\n".join(f"- {e}" for e in errors)
                + "\nFix them and respond only with the valid configuration."
            )
            last_text = clean
        log.error("Retries exhausted; returning last unvalidated output.")
        self.sink.emit(last_text, {"attempt": "final", "valid": False, "tokens": self.last_tokens})
        return last_text


# ---------- 6. Example usage ----------
if __name__ == "__main__":
    import sys
    prompt = sys.argv[1] if len(sys.argv) > 1 else "Create a standard ACL 10 that permits 192.168.0.0/24."
    backend = OllamaBackend()
    orch = Orchestrator(
        backend=backend,
        validators=[
            WildcardValidator(expected_cidr=24),
            PlaceholderValidator(),
            OspfRouterIdValidator(),
        ],
        sink=ConsoleSink(),
        max_retries=1,
    )
    result = orch.run(prompt, max_tokens=200)
    print("\n--- Final result ---")
    print(result)
    print(f"\nTokens used: {orch.last_tokens}")
