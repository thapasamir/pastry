"""ClipboardWatcher resilience.

The watcher polls the pasteboard forever; a single failing capture (a flaky
index write, an odd pasteboard value) must NOT kill the loop, or capture stops
silently and the UI shows stale history until the daemon is restarted. These run
with fakes — no real clipboard or embedding model.
"""
from __future__ import annotations

import asyncio

from engine.watcher import ClipboardWatcher


class FakePasteboard:
    """Serves a fixed list of copies, one per poll, then goes quiet."""

    def __init__(self, texts: list[str]) -> None:
        self._pending = list(texts)
        self._count = 0

    def change_count(self) -> int:
        # Bump the counter only while copies remain, so once the list is drained
        # the watcher sees no change and idles instead of re-capturing.
        if self._pending:
            self._count += 1
        return self._count

    def is_concealed(self) -> bool:
        return False

    def get_text(self) -> str:
        return self._pending.pop(0)

    def get_image_png(self):
        return None

    def source_app(self):
        return ("TestApp", "com.example.test")


class FakeEngine:
    """Raises on a poison clip, records the rest, and stops the loop when done."""

    def __init__(self, stop: asyncio.Event, saved: list[str]) -> None:
        self._stop = stop
        self._saved = saved

    async def save_clip(self, text: str, **source):
        if text == "BOOM":
            raise RuntimeError("indexing blew up")
        self._saved.append(text)
        self._stop.set()  # captured what we wanted — let the watcher wind down
        return None


def test_watcher_survives_a_failing_capture():
    """A capture that raises must not stop later copies from being saved."""
    saved: list[str] = []

    async def main() -> None:
        stop = asyncio.Event()
        pb = FakePasteboard(["BOOM", "good"])
        engine = FakeEngine(stop, saved)
        watcher = ClipboardWatcher(engine, pb, poll_interval=0.001)

        task = asyncio.create_task(watcher.run(stop))
        # FakeEngine sets `stop` once it records "good"; bail out if that never
        # happens (i.e. the watcher died on "BOOM") so the test fails fast.
        await asyncio.wait_for(stop.wait(), timeout=2.0)
        await task

    asyncio.run(main())

    # "good" was copied *after* the poison "BOOM" clip — its presence proves the
    # watcher kept polling through the exception.
    assert saved == ["good"]
