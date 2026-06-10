"""Wire protocol between the engine and the Swift UI.

The transport is a Unix domain socket carrying newline-delimited JSON: one JSON
object per line in each direction. That framing is trivial to produce and parse
from Swift (read to ``\\n``, decode) and avoids any length-prefix bookkeeping.

Request:   {"command": "search", "params": {"query": "sql", "limit": 20}}
Response:  {"ok": true,  "result": {...}}
           {"ok": false, "error": "unknown command: frobnicate"}
"""
from __future__ import annotations

import json
from dataclasses import dataclass, field


class ProtocolError(ValueError):
    """Raised when an incoming line is not a well-formed request."""


@dataclass(frozen=True)
class Request:
    command: str
    params: dict = field(default_factory=dict)

    @classmethod
    def decode(cls, line: str | bytes) -> "Request":
        """Parse one request line. Raises :class:`ProtocolError` if malformed."""
        if isinstance(line, bytes):
            line = line.decode("utf-8")
        try:
            data = json.loads(line)
        except json.JSONDecodeError as exc:
            raise ProtocolError(f"invalid JSON: {exc}") from exc
        if not isinstance(data, dict) or "command" not in data:
            raise ProtocolError("request must be an object with a 'command'")
        params = data.get("params", {})
        if not isinstance(params, dict):
            raise ProtocolError("'params' must be an object")
        return cls(command=str(data["command"]), params=params)


@dataclass(frozen=True)
class Response:
    ok: bool
    result: object = None
    error: str | None = None

    @classmethod
    def success(cls, result: object = None) -> "Response":
        return cls(ok=True, result=result)

    @classmethod
    def failure(cls, message: str) -> "Response":
        return cls(ok=False, error=message)

    def encode(self) -> bytes:
        """Serialise to a single newline-terminated JSON line."""
        if self.ok:
            payload = {"ok": True, "result": self.result}
        else:
            payload = {"ok": False, "error": self.error}
        return (json.dumps(payload) + "\n").encode("utf-8")
