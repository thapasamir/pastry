"""Command-line entry point: ``python -m engine <command>``.

    run                 start the daemon (clipboard watcher + socket server)
    search "<query>"    semantic search, printed to the terminal
    recent              list recently copied clips
    ping                check that a running daemon answers on its socket

``search`` and ``recent`` build an engine directly and are meant for poking at
the history when the daemon is not running; ``ping`` talks to a live daemon over
its socket.
"""
from __future__ import annotations

import argparse
import asyncio
import json
import logging
import signal

from .config import Settings
from .engine import Engine
from .models import Clip
from .server import Server
from .watcher import ClipboardWatcher


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    _configure_logging(args.verbose)

    settings = Settings.from_env()
    handler = args.handler
    return handler(args, settings)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="engine", description=__doc__.splitlines()[0])
    parser.add_argument(
        "-v", "--verbose", action="store_true", help="enable debug logging"
    )
    sub = parser.add_subparsers(required=True)

    run = sub.add_parser("run", help="start the daemon")
    run.set_defaults(handler=_run_daemon)

    search = sub.add_parser("search", help="semantic search over history")
    search.add_argument("query")
    search.add_argument("--limit", type=int, default=20)
    search.set_defaults(handler=_run_search)

    recent = sub.add_parser("recent", help="list recently copied clips")
    recent.add_argument("--limit", type=int, default=20)
    recent.set_defaults(handler=_run_recent)

    ping = sub.add_parser("ping", help="check that the daemon is responding")
    ping.set_defaults(handler=_run_ping)

    return parser


# --- subcommands ------------------------------------------------------------


def _run_daemon(args: argparse.Namespace, settings: Settings) -> int:
    asyncio.run(_serve(settings))
    return 0


async def _serve(settings: Settings) -> None:
    engine = Engine.create(settings)
    server = Server(engine, settings)
    watcher = ClipboardWatcher(
        engine, engine.pasteboard, poll_interval=settings.poll_interval
    )
    stop = asyncio.Event()

    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, stop.set)

    await server.start()
    watch_task = asyncio.create_task(watcher.run(stop), name="clipboard-watcher")
    serve_task = asyncio.create_task(server.serve_forever(), name="socket-server")

    logging.getLogger(__name__).info("engine ready — press Ctrl+C to stop")
    await stop.wait()

    for task in (watch_task, serve_task):
        task.cancel()
    await asyncio.gather(watch_task, serve_task, return_exceptions=True)
    await server.close()
    engine.close()
    logging.getLogger(__name__).info("engine stopped")


def _run_search(args: argparse.Namespace, settings: Settings) -> int:
    engine = Engine.create(settings)
    try:
        clips = asyncio.run(engine.search(args.query, args.limit))
    finally:
        engine.close()
    _print_clips(clips)
    return 0


def _run_recent(args: argparse.Namespace, settings: Settings) -> int:
    engine = Engine.create(settings)
    try:
        clips = engine.recent(args.limit)
    finally:
        engine.close()
    _print_clips(clips)
    return 0


def _run_ping(args: argparse.Namespace, settings: Settings) -> int:
    try:
        reply = asyncio.run(_socket_roundtrip(settings, {"command": "ping"}))
    except (FileNotFoundError, ConnectionRefusedError):
        print("daemon is not running")
        return 1
    print("ok" if reply.get("ok") else f"error: {reply.get('error')}")
    return 0


async def _socket_roundtrip(settings: Settings, request: dict) -> dict:
    reader, writer = await asyncio.open_unix_connection(str(settings.socket_path))
    try:
        writer.write((json.dumps(request) + "\n").encode("utf-8"))
        await writer.drain()
        line = await reader.readline()
    finally:
        writer.close()
    return json.loads(line)


def _print_clips(clips: list[Clip]) -> None:
    if not clips:
        print("(no clips)")
        return
    for clip in clips:
        print(f"#{clip.id:<5} [{clip.kind:<5}] {clip.preview}")


def _configure_logging(verbose: bool) -> None:
    logging.basicConfig(
        level=logging.DEBUG if verbose else logging.INFO,
        format="%(asctime)s %(levelname)-7s %(name)s: %(message)s",
        datefmt="%H:%M:%S",
    )


if __name__ == "__main__":
    raise SystemExit(main())
