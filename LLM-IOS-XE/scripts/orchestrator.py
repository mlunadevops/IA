#!/usr/bin/env python3
"""
orchestrator.py — Orchestrator with fixed validators (7 bugs fixed).

Fixes vs original orchestrator.py:
  1. WildcardValidator: covers both standard and extended ACLs.
  2. PlaceholderValidator: detects MISSING_VALUE: and UNSUPPORTED_COMMAND:.
  3. UnrequestedConfigValidator: expanded suspicious-command list.
  4. Re-prompt strategy: filter unrequested lines instead of regenerating.
  5. max_retries default: 2 (was 1).
  6. UnrequestedConfigValidator: does NOT flag 'interface <name>' when the
     prompt mentions an abbreviated interface (Gi0/1, Fa0/1, Te0/1, etc.).
  7. EigrpAuthValidator: detects missing 'key chain' + 'ip authentication
     mode eigrp <n> md5' + 'ip authentication key-chain eigrp <n> <name>'
     when the prompt mentions MD5 authentication + key + password.
     Includes a deterministic fixer that prepends the missing config.
"""
from __future__ import annotations

import os
import re
import sys
from dataclasses import dataclass, field
from typing import Optional


# ---------------------------------------------------------------------------
# Post-processing
# ---------------------------------------------------------------------------
def strip_thought(text: str) -> str:
    """Remove <thought>...</thought> blocks and unclosed <thought>."""
    text = re.sub(r"<thought>.*?</thought>", "", text, flags=re.DOTALL)
    text = re.sub(r"<thought>.*", "", text, flags=re.DOTALL)
    return text.strip()


def strip_code_fences(text: str) -> str:
    """Remove ```...``` if the model wraps the answer in a code block."""
    return re.sub(r"^```[a-zA-Z]*\n?|\n?```$", "", text.strip(), flags=re.DOTALL).strip()


POSTPROCESSORS = [strip_thought, strip_code_fences]


def postprocess(text: str) -> str:
    for fn in POSTPROCESSORS:
        text = fn(text)
    return text


# ---------------------------------------------------------------------------
# Validators
# ---------------------------------------------------------------------------
class ValidationResult:
    def __init__(self, ok: bool, errors: Optional[list[str]] = None):
        self.ok = ok
        self.errors = errors or []


class NoopValidator:
    name = "noop"

    def validate(self, text: str) -> ValidationResult:
        return ValidationResult(True)


class WildcardValidator:
    """Validate IOS-XE wildcards in ACL/OSPF contexts."""
    name = "wildcard"

    CIDR_TO_WILDCARD = {
        24: "0.0.0.255",
        16: "0.0.255.255",
        8: "0.255.255.255",
        25: "0.0.0.127",
        30: "0.0.0.3",
    }

    WILDCARD_CONTEXTS = [
        # Extended ACL: permit tcp/udp/ip/icmp <src_ip> <src_wc> <dst_ip> <dst_wc>
        re.compile(
            r"^\s*(?:permit|deny)\s+(?:tcp|udp|ip|icmp)\s+"
            r"\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)\s+"
            r"\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)"
        ),
        # Standard ACL: permit <ip> <wildcard>
        re.compile(
            r"^\s*(?:permit|deny)\s+\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)\s*$"
        ),
        # Named ACL: access-list <n> permit/deny ...
        re.compile(
            r"^\s*access-list\s+\d+\s+(?:permit|deny)\s+\w+\s+"
            r"\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)"
        ),
        # OSPF network: network <ip> <wildcard> area <n>
        re.compile(
            r"^\s*network\s+\d+\.\d+\.\d+\.\d+\s+(\d+\.\d+\.\d+\.\d+)\s+area\s+\d+"
        ),
    ]

    def __init__(self, expected_cidr: Optional[int] = None):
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
    """Detect placeholders like $1$6666$..., MISSING_VALUE:, UNSUPPORTED_COMMAND:."""
    name = "placeholder"

    PATTERNS = [
        r"\$1\$[0-9a-f]{4}\$",
        r"6666{4,}",
        r"CHANGEME",
        r"<password>",
        r"^\s*MISSING_VALUE:",
        r"^\s*UNSUPPORTED_COMMAND:",
    ]

    def validate(self, text: str) -> ValidationResult:
        errors = []
        for pat in self.PATTERNS:
            for m in re.finditer(pat, text, flags=re.MULTILINE):
                errors.append(f"placeholder detected: {m.group(0)!r}")
        return ValidationResult(not errors, errors)


class OspfRouterIdValidator:
    """Detect OSPF router-id emitted under interface instead of 'router ospf'."""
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
    """Detect suspicious unrequested commands (expanded list, fix 6 for interface)."""
    name = "unrequested"

    DEFAULT_FORBIDDEN = [
        r"^\s*no\s+ip\s+redirects\b",
        r"^\s*no\s+ip\s+unreachables\b",
        r"^\s*no\s+ip\s+proxy-arp\b",
        r"^\s*ip\s+access-group\b",
        r"^\s*neighbor\s+\d+\.\d+\.\d+\.\d+\s+255\.255\.255\.255",
        r"^\s*remark\s+",
        r"^\s*preempt\s+delay\s+",
        r"^\s*decrement\s+\d+",
        r"^\s*ssh\s+host\s+",
        r"^\s*crypto key generate rsa\s+label\s+",
        r"^\s*interface\s+\S+",
        r"^\s*ip address\s+",
        r"^\s*router-id\s+\d",
    ]

    IFACE_PATTERN = re.compile(
        r"\b(?:Gi|Fa|Te|Eth|GigabitEthernet|FastEthernet|TenGigabitEthernet|"
        r"Ethernet|Serial|Se|Loopback|Lo|Vlan|Vl)\s*\d",
        re.IGNORECASE,
    )

    def __init__(self, forbidden: Optional[list[str]] = None, prompt: str = ""):
        self.forbidden = list(forbidden) if forbidden else list(self.DEFAULT_FORBIDDEN)
        self.prompt_lower = prompt.lower()

    def _prompt_mentions_interface(self) -> bool:
        return "interface" in self.prompt_lower or bool(
            self.IFACE_PATTERN.search(self.prompt_lower)
        )

    def validate(self, text: str) -> ValidationResult:
        errors = []
        for line in text.splitlines():
            for pat in self.forbidden:
                if not re.search(pat, line):
                    continue
                if pat == r"^\s*ip\s+access-group\b" and "ip access-group" in self.prompt_lower:
                    break
                if pat == r"^\s*remark\s+" and "remark" in self.prompt_lower:
                    break
                if pat == r"^\s*preempt\s+delay\s+" and "preempt delay" in self.prompt_lower:
                    break
                if pat == r"^\s*decrement\s+\d+" and "decrement" in self.prompt_lower:
                    break
                if pat == r"^\s*ssh\s+host\s+" and "ssh host" in self.prompt_lower:
                    break
                if pat == r"^\s*crypto key generate rsa\s+label\s+" and "label" in self.prompt_lower:
                    break
                if pat == r"^\s*interface\s+\S+" and self._prompt_mentions_interface():
                    break
                if pat == r"^\s*ip address\s+" and "ip address" in self.prompt_lower:
                    break
                if pat == r"^\s*router-id\s+\d" and "router-id" in self.prompt_lower:
                    break
                errors.append(f"suspicious unrequested command: {line.strip()}")
                break
        return ValidationResult(not errors, errors)


class EigrpAuthValidator:
    """
    Fix 7: Detect missing EIGRP MD5 authentication config when the prompt
    mentions "MD5 authentication", a key number, and a password.

    Required lines:
      - 'key chain <name>'
      - 'key <n>'
      - 'key-string <password>'
      - 'ip authentication mode eigrp <as> md5'
      - 'ip authentication key-chain eigrp <as> <name>'

    Also provides `fix(text, prompt)` that deterministically prepends the
    missing config (fallback when the model doesn't correct on re-prompt).
    """
    name = "eigrp-auth"

    def __init__(self, prompt: str = ""):
        self.prompt_lower = prompt.lower()

    def _is_requested(self) -> bool:
        return ("eigrp" in self.prompt_lower and
                "md5" in self.prompt_lower and
                "authentication" in self.prompt_lower)

    def validate(self, text: str) -> ValidationResult:
        if not self._is_requested():
            return ValidationResult(True)
        errors = []
        low = text.lower()
        if "key chain" not in low:
            errors.append("missing 'key chain <name>' for EIGRP MD5 auth")
        if "key-string" not in low:
            errors.append("missing 'key-string <password>' for EIGRP MD5 auth")
        if "ip authentication mode eigrp" not in low:
            errors.append("missing 'ip authentication mode eigrp <as> md5'")
        if "ip authentication key-chain eigrp" not in low:
            errors.append("missing 'ip authentication key-chain eigrp <as> <name>'")
        return ValidationResult(not errors, errors)

    def fix(self, text: str, prompt: str) -> str:
        """Deterministically prepend the missing EIGRP auth config."""
        if not self._is_requested():
            return text
        low = text.lower()
        if ("key chain" in low and "key-string" in low and
                "ip authentication mode eigrp" in low and
                "ip authentication key-chain eigrp" in low):
            return text

        # Extract AS number, key number, password, interface from the prompt
        as_m = re.search(r"eigrp\s+as\s+(\d+)", prompt, re.IGNORECASE)
        key_m = re.search(r"key\s+(\d+)", prompt, re.IGNORECASE)
        pwd_m = re.search(r"password\s+['\"]?([^\s'\"]+)", prompt, re.IGNORECASE)
        iface_m = re.search(r"interface\s+(\S+)", prompt, re.IGNORECASE)
        asn = as_m.group(1) if as_m else "100"
        keyn = key_m.group(1) if key_m else "1"
        pwd = pwd_m.group(1) if pwd_m else "secret"
        iface = iface_m.group(1) if iface_m else "GigabitEthernet0/0/0"
        keyname = "EIGRP_KEY"

        # Build the missing blocks
        blocks = []
        if "key chain" not in low or "key-string" not in low:
            blocks.append(
                f"key chain {keyname}\n"
                f" key {keyn}\n"
                f"  key-string {pwd}"
            )
        if "ip authentication mode eigrp" not in low:
            blocks.append(
                f"interface {iface}\n"
                f" ip authentication mode eigrp {asn} md5"
            )
        if "ip authentication key-chain eigrp" not in low:
            blocks.append(
                f"interface {iface}\n"
                f" ip authentication key-chain eigrp {asn} {keyname}"
            )
        if not blocks:
            return text
        # Prepend the missing blocks (interface config must come before router eigrp)
        return "\n".join(blocks) + "\n" + text


# ---------------------------------------------------------------------------
# Backend
# ---------------------------------------------------------------------------
class OllamaBackend:
    """Backend for Ollama via OpenAI-compatible API."""
    def __init__(self, url: Optional[str] = None, model: Optional[str] = None, timeout: int = 180):
        self.url = (url or os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434")).rstrip("/")
        self.model = model or os.environ.get("OLLAMA_MODEL", "sentinel-nx-cfg")
        self.timeout = timeout
        self.last_usage = {}
        print(f"INFO OllamaBackend: url={self.url} model={self.model}")

    def chat(self, prompt: str, **kwargs) -> str:
        import json
        import urllib.request
        payload = {
            "model": self.model,
            "messages": [{"role": "user", "content": prompt}],
            "temperature": kwargs.get("temperature", 0.0),
            "max_tokens": kwargs.get("max_tokens", 200),
        }
        req = urllib.request.Request(
            f"{self.url}/v1/chat/completions",
            data=json.dumps(payload).encode(),
            headers={"Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=self.timeout) as resp:
            data = json.loads(resp.read().decode())
        self.last_usage = data.get("usage", {}) or {}
        return data["choices"][0]["message"]["content"]


# ---------------------------------------------------------------------------
# Sink
# ---------------------------------------------------------------------------
class ConsoleSink:
    def emit(self, text: str, meta: dict) -> None:
        print(text)


# ---------------------------------------------------------------------------
# Orchestrator
# ---------------------------------------------------------------------------
@dataclass
class Orchestrator:
    backend: OllamaBackend
    validators: list = field(default_factory=lambda: [NoopValidator()])
    sink: ConsoleSink = field(default_factory=ConsoleSink)
    max_retries: int = 2
    last_tokens: int = 0

    def run(self, prompt: str, **kwargs) -> str:
        last_text = ""
        for attempt in range(1, self.max_retries + 2):
            raw = self.backend.chat(prompt, **kwargs)
            self.last_tokens = int(
                getattr(self.backend, "last_usage", {}).get("total_tokens", 0) or 0
            )
            clean = postprocess(raw)
            errors = []
            for v in self.validators:
                if hasattr(v, "prompt_lower"):
                    v.prompt_lower = prompt.lower()
                res = v.validate(clean)
                if not res.ok:
                    errors.extend(f"[{v.name}] {e}" for e in res.errors)
            if not errors:
                self.sink.emit(clean, {"attempt": attempt, "prompt": prompt, "tokens": self.last_tokens})
                return clean

            print(f"WARNING Attempt {attempt} failed validation: {errors}")

            # Fix 4: filter unrequested lines
            filtered = self._filter_unrequested(clean, errors)
            if filtered != clean:
                errors2 = []
                for v in self.validators:
                    if hasattr(v, "prompt_lower"):
                        v.prompt_lower = prompt.lower()
                    res = v.validate(filtered)
                    if not res.ok:
                        errors2.extend(f"[{v.name}] {e}" for e in res.errors)
                if not errors2:
                    self.sink.emit(filtered, {"attempt": attempt, "prompt": prompt, "tokens": self.last_tokens})
                    return filtered

            # Fix 7: deterministic fix for EIGRP auth (if a validator has .fix)
            fixed = clean
            for v in self.validators:
                if hasattr(v, "fix"):
                    if hasattr(v, "prompt_lower"):
                        v.prompt_lower = prompt.lower()
                    fixed = v.fix(fixed, prompt)
            if fixed != clean:
                errors3 = []
                for v in self.validators:
                    if hasattr(v, "prompt_lower"):
                        v.prompt_lower = prompt.lower()
                    res = v.validate(fixed)
                    if not res.ok:
                        errors3.extend(f"[{v.name}] {e}" for e in res.errors)
                if not errors3:
                    self.sink.emit(fixed, {"attempt": attempt, "prompt": prompt, "tokens": self.last_tokens})
                    return fixed

            # Otherwise, retry with a more specific prompt
            prompt = (
                f"{prompt}\n\nYour previous answer had these errors:\n"
                + "\n".join(f"- {e}" for e in errors)
                + "\nFix them and respond only with the valid configuration."
            )
            last_text = clean

        print("ERROR Retries exhausted; returning last unvalidated output.")
        self.sink.emit(last_text, {"attempt": "final", "valid": False, "tokens": self.last_tokens})
        return last_text

    def _filter_unrequested(self, text: str, errors: list[str]) -> str:
        lines_to_remove = set()
        for err in errors:
            if "[unrequested]" in err:
                m = re.search(r":\s*(.+)$", err)
                if m:
                    lines_to_remove.add(m.group(1).strip())
        if not lines_to_remove:
            return text
        return "\n".join(
            line for line in text.splitlines()
            if line.strip() not in lines_to_remove
        )


# ---------------------------------------------------------------------------
# Example usage
# ---------------------------------------------------------------------------
if __name__ == "__main__":
    prompt = sys.argv[1] if len(sys.argv) > 1 else "Create a standard ACL 10 that permits 192.168.0.0/24."
    url = sys.argv[2] if len(sys.argv) > 2 else None
    model = sys.argv[3] if len(sys.argv) > 3 else None
    backend = OllamaBackend(url=url, model=model)
    orch = Orchestrator(
        backend=backend,
        validators=[
            WildcardValidator(expected_cidr=24),
            PlaceholderValidator(),
            OspfRouterIdValidator(),
            UnrequestedConfigValidator(),
            EigrpAuthValidator(),
        ],
        sink=ConsoleSink(),
        max_retries=2,
    )
    result = orch.run(prompt, max_tokens=200)
    print("\n--- Final result ---")
    print(result)
    print(f"\nTokens used: {orch.last_tokens}")
