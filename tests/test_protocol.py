"""Wire protocol: request parsing and response framing."""
from __future__ import annotations

import json

import pytest

from engine.protocol import ProtocolError, Request, Response


def test_decode_request_with_params():
    req = Request.decode('{"command": "search", "params": {"query": "sql"}}')
    assert req.command == "search"
    assert req.params == {"query": "sql"}


def test_decode_request_defaults_params_to_empty():
    req = Request.decode('{"command": "ping"}')
    assert req.params == {}


def test_decode_accepts_bytes():
    req = Request.decode(b'{"command": "recent"}')
    assert req.command == "recent"


@pytest.mark.parametrize(
    "line",
    [
        "not json",
        "[1, 2, 3]",                       # not an object
        '{"params": {}}',                  # missing command
        '{"command": "x", "params": []}',  # params not an object
    ],
)
def test_decode_rejects_malformed(line):
    with pytest.raises(ProtocolError):
        Request.decode(line)


def test_success_response_round_trips():
    raw = Response.success({"clips": []}).encode()
    assert raw.endswith(b"\n")
    assert json.loads(raw) == {"ok": True, "result": {"clips": []}}


def test_failure_response_round_trips():
    raw = Response.failure("unknown command: nope").encode()
    assert json.loads(raw) == {"ok": False, "error": "unknown command: nope"}
