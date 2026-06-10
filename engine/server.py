"""Unix-socket server exposing the engine to the Swift UI.

One asyncio server accepts connections on ``settings.socket_path`` and speaks the
newline-delimited JSON protocol in :mod:`engine.protocol`. Each command maps to
an engine operation; a bad or unknown request yields an error response but never
drops the connection, so a long-lived UI client stays connected.
"""
from __future__ import annotations

import asyncio
import logging
import os

from .config import Settings
from .engine import Engine
from .models import ClipKind
from .protocol import ProtocolError, Request, Response

log = logging.getLogger(__name__)

# Hard cap on a single request line so a misbehaving client cannot make us buffer
# unbounded data while reading up to the newline.
_MAX_LINE = 4 * 1024 * 1024


class Server:
    """Serve engine commands over a Unix domain socket."""

    def __init__(self, engine: Engine, settings: Settings) -> None:
        self._engine = engine
        self._settings = settings
        self._server: asyncio.AbstractServer | None = None

    async def start(self) -> None:
        path = self._settings.socket_path
        # A leftover socket file from a previous run would block binding.
        _unlink_if_exists(path)
        self._server = await asyncio.start_unix_server(
            self._handle_client, path=str(path), limit=_MAX_LINE
        )
        log.info("listening on %s", path)

    async def serve_forever(self) -> None:
        assert self._server is not None, "call start() first"
        async with self._server:
            await self._server.serve_forever()

    async def close(self) -> None:
        if self._server is not None:
            self._server.close()
            await self._server.wait_closed()
        _unlink_if_exists(self._settings.socket_path)

    async def _handle_client(
        self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter
    ) -> None:
        peer = "ui-client"
        log.debug("%s connected", peer)
        try:
            while not reader.at_eof():
                line = await reader.readline()
                if not line:
                    break
                response = await self._dispatch(line)
                writer.write(response.encode())
                await writer.drain()
        except (ConnectionResetError, asyncio.IncompleteReadError):
            pass
        finally:
            writer.close()
            log.debug("%s disconnected", peer)

    async def _dispatch(self, line: bytes) -> Response:
        try:
            request = Request.decode(line)
        except ProtocolError as exc:
            return Response.failure(str(exc))

        handler = _HANDLERS.get(request.command)
        if handler is None:
            return Response.failure(f"unknown command: {request.command}")
        try:
            return await handler(self._engine, request.params)
        except Exception as exc:  # noqa: BLE001 — surface any handler error to the client
            log.exception("command %r failed", request.command)
            return Response.failure(f"{request.command} failed: {exc}")


# --- command handlers -------------------------------------------------------
#
# Each takes the engine and the request params and returns a Response. Kept as
# small free functions so the command table reads as a single map.


async def _cmd_ping(engine: Engine, params: dict) -> Response:
    return Response.success({"pong": True})


async def _cmd_search(engine: Engine, params: dict) -> Response:
    query = str(params.get("query", ""))
    limit = _as_limit(params.get("limit"), default=20)
    kind = _as_kind(params.get("kind"))
    clips = await engine.search(query, limit, kind)
    return Response.success({"clips": [c.to_dict() for c in clips]})


async def _cmd_recent(engine: Engine, params: dict) -> Response:
    limit = _as_limit(params.get("limit"), default=50)
    kind = _as_kind(params.get("kind"))
    clips = engine.recent(limit, kind)
    return Response.success({"clips": [c.to_dict() for c in clips]})


async def _cmd_copy(engine: Engine, params: dict) -> Response:
    clip_id = _require_id(params)
    clip = engine.copy_to_clipboard(clip_id)
    if clip is None:
        return Response.failure(f"no clip with id {clip_id}")
    return Response.success({"clip": clip.to_dict()})


async def _cmd_delete(engine: Engine, params: dict) -> Response:
    clip_id = _require_id(params)
    deleted = await engine.delete(clip_id)
    return Response.success({"deleted": deleted})


async def _cmd_clear(engine: Engine, params: dict) -> Response:
    cleared = await engine.clear_all()
    return Response.success({"cleared": cleared})


async def _cmd_pin(engine: Engine, params: dict) -> Response:
    clip_id = _require_id(params)
    pinned = bool(params.get("pinned", True))
    updated = engine.set_pin(clip_id, pinned)
    if not updated:
        return Response.failure(f"no clip with id {clip_id}")
    return Response.success({"pinned": pinned})


_HANDLERS = {
    "ping": _cmd_ping,
    "search": _cmd_search,
    "recent": _cmd_recent,
    "copy": _cmd_copy,
    "delete": _cmd_delete,
    "clear": _cmd_clear,
    "pin": _cmd_pin,
}


def _as_kind(value: object) -> ClipKind | None:
    """Optional kind filter; anything missing or unrecognised means all kinds.

    Lenient on purpose: a newer UI sending a kind this engine doesn't know
    should degrade to an unfiltered list, not an error.
    """
    if not isinstance(value, str):
        return None
    try:
        return ClipKind(value)
    except ValueError:
        return None


def _as_limit(value: object, *, default: int) -> int:
    """Coerce a client-supplied limit to a sane positive int."""
    try:
        limit = int(value)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default
    return max(1, min(limit, 200))


def _require_id(params: dict) -> int:
    try:
        return int(params["id"])
    except (KeyError, TypeError, ValueError) as exc:
        raise ProtocolError("expected integer 'id'") from exc


def _unlink_if_exists(path) -> None:
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
