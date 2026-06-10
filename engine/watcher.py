"""Background clipboard watcher.

macOS does not notify on clipboard changes, so we poll ``changeCount`` and react
only when it moves. The loop is async and cooperative: it sleeps between polls
and stops promptly when its stop event is set. The actual work — classifying,
storing, indexing — is delegated to the engine.
"""
from __future__ import annotations

import asyncio
import logging

from .clipboard import Pasteboard
from .engine import Engine

log = logging.getLogger(__name__)


class ClipboardWatcher:
    """Poll the pasteboard and hand new text to the engine."""

    def __init__(
        self, engine: Engine, pasteboard: Pasteboard, *, poll_interval: float
    ) -> None:
        self._engine = engine
        self._pb = pasteboard
        self._interval = poll_interval

    async def run(self, stop: asyncio.Event) -> None:
        """Watch until *stop* is set.

        The starting change count is seeded so we ignore whatever happened to be
        on the clipboard before the engine launched, and only capture genuinely
        new copies.
        """
        last_seen = self._pb.change_count()
        log.info("watching clipboard (poll=%.2fs)", self._interval)

        while not stop.is_set():
            await _sleep_or_stop(stop, self._interval)
            if stop.is_set():
                break

            # A single bad clip (e.g. an indexing or pasteboard error) must never
            # kill the watcher — otherwise capture silently stops and the UI keeps
            # showing stale history until the daemon is restarted. We advance
            # last_seen *before* capturing so a poison clip is skipped rather than
            # retried forever, then swallow and log any failure and keep polling.
            try:
                count = self._pb.change_count()
                if count == last_seen:
                    continue
                last_seen = count
                await self._capture()
            except Exception:  # noqa: BLE001 — resilience is the whole point here
                log.exception("clipboard capture failed; still watching")

    async def _capture(self) -> None:
        if self._pb.is_concealed():
            log.debug("skipping concealed/transient clipboard contents")
            return

        # The frontmost app right now is, within one poll interval, the app the
        # copy happened in — recorded so the UI can show where a clip came from.
        source_app, source_bundle_id = self._pb.source_app()

        # Text wins when both are present: apps like spreadsheets put a TIFF
        # rendering alongside copied text, and treating those as images would
        # turn every cell copy into a screenshot. Pure images (screenshots,
        # copied pictures) have no string and fall through to image capture.
        text = self._pb.get_text()
        if text:
            clip = await self._engine.save_clip(
                text, source_app=source_app, source_bundle_id=source_bundle_id
            )
        else:
            image = self._pb.get_image_png()
            if image is None:
                return
            data, size = image
            clip = await self._engine.save_image(
                data, size, source_app=source_app, source_bundle_id=source_bundle_id
            )
        if clip is not None:
            log.info("saved clip #%d (%s)", clip.id, clip.kind)


async def _sleep_or_stop(stop: asyncio.Event, timeout: float) -> None:
    """Sleep for *timeout*, returning early if *stop* is set meanwhile."""
    try:
        await asyncio.wait_for(stop.wait(), timeout=timeout)
    except asyncio.TimeoutError:
        pass
