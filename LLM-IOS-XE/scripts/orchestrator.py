#!/usr/bin/env python3
"""
Generic orchestrator: LLM -> post-processing -> validation -> sink.
It does not depend on GNS3 or Cisco; everything is pluggable.
"""
from __future__ import annotations
import re
import json
import logging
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
    Validate IOS-XE wildcards: for a known IP/mask, check that the wildcard
    is correct. Configurable with CIDR -> wildcard rules.
    """
    name = "wildcard"

    CIDR_TO_WILDCARD = {
        24: "0.0.0.255",
        16: "0.0.255.255",
        8:  "0.255.255.255",
        25: "0.0.0.127",
        30: "0.0.0.3",
    }

    def __init__(self, expected_cidr: int | None = None):
        self.expected_cidr = expected_cidr

    def validate(self, text: str) -> ValidationResult:
        errors = []
        for line in text.splitlines():
            m = re.search(r"(\d+\.\d+\.\d+\.\d+)\s+(\d+\.\d+\.\d+\.\d+)", line)
            if not m:
                continue
            ip, wc = m.group(1), m.group(2)
            if self.expected_cidr and wc != self.CIDR_TO_WILDCARD.get(self.expected_cidr):
                errors.append(
                    f"wildcard {wc} for {ip} does not match /{self.expected_cidr} "
                    f"(expected {self.CIDR_TO_WILDCARD[self.expected_cidr]})"
                )
        return ValidationResult(not errors, errors)


class PlaceholderValidator:
    """Detect placeholders like $1$6666$... or invented hashes."""
    name = "placeholder"
    PATTERNS = [r"\$1\$[0-9a-f]{4}\$", r"6666{4,}", r"CHANGEME", r"<password>"]

    def validate(self, text: str) -> ValidationResult:
        errors = [f"placeholder detected: {p}" for p in self.PATTERNS if re.search(p, text)]
        return ValidationResult(not errors, errors)


# ---------- 3. LLM Backend (abstract) ----------
class LLMBackend(Protocol):
    def chat(self, prompt: str, **kwargs: Any) -> str: ...


class OllamaBackend:
    """Backend for Ollama via OpenAI-compatible API."""
    def __init__(self, url: str, model: str, timeout: int = 180):
        self.url = url.rstrip("/")
        self.model = model
        self.timeout = timeout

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

    def run(self, prompt: str, **kwargs: Any) -> str:
        last_text = ""
        for attempt in range(1, self.max_retries + 2):
            raw = self.backend.chat(prompt, **kwargs)
            clean = postprocess(raw)
            errors = []
            for v in self.validators:
                res = v.validate(clean)
                if not res.ok:
                    errors.extend(f"[{v.name}] {e}" for e in res.errors)
            if not errors:
                self.sink.emit(clean, {"attempt": attempt, "prompt": prompt})
                return clean
            log.warning("Attempt %d failed validation: %s", attempt, errors)
            prompt = (
                f"{prompt}\n\nYour previous answer had these errors:\n"
                + "\n".join(f"- {e}" for e in errors)
                + "\nFix them and respond only with the valid configuration."
            )
            last_text = clean
        log.error("Retries exhausted; returning last unvalidated output.")
        self.sink.emit(last_text, {"attempt": "final", "valid": False})
        return last_text


# ---------- 6. Example usage ----------
if __name__ == "__main__":
    import sys
    prompt = sys.argv[1] if len(sys.argv) > 1 else "Create a standard ACL 10 that permits 192.168.0.0/24."
    backend = OllamaBackend(
        url="http://192.168.0.126:11434",
        model="sentinel-strict:latest",
    )
    orch = Orchestrator(
        backend=backend,
        validators=[WildcardValidator(expected_cidr=24), PlaceholderValidator()],
        sink=ConsoleSink(),
        max_retries=1,
    )
    result = orch.run(prompt, max_tokens=200)
    print("\n--- Final result ---")
    print(result)
