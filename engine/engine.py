"""The engine facade — the one object the watcher, server, and CLI talk to.

It owns the store (truth), the index (search), and the pasteboard, and exposes a
small set of high-level operations. Collaborators are injected so tests can pass
fakes; :meth:`Engine.create` does the real wiring from :class:`Settings`.

Embedding is the only meaningful CPU cost, so index reads and writes run in a
thread executor to keep the asyncio loop responsive, serialised by a lock since
they share one Chroma client.
"""
from __future__ import annotations

import asyncio
import hashlib
import logging
import threading
import time
from pathlib import Path
from typing import Callable

from .clipboard import Pasteboard
from .config import Settings
from .index import SemanticIndex
from .models import Clip, ClipKind, detect_kind, human_size
from .store import ClipStore

log = logging.getLogger(__name__)


class Engine:
    def __init__(
        self,
        store: ClipStore,
        index: SemanticIndex,
        pasteboard: Pasteboard,
        *,
        time_fn: Callable[[], float] = time.time,
        max_items: int = 0,
        max_age_days: int = 0,
        image_max_age_days: int = 0,
        images_dir: Path | None = None,
        max_image_bytes: int = 20 * 1024 * 1024,
    ) -> None:
        self._store = store
        self._index = index
        self._pasteboard = pasteboard
        self._now = time_fn
        self._index_lock = threading.Lock()
        self._max_items = max_items
        self._max_age_seconds = max_age_days * 86_400
        self._image_max_age_seconds = image_max_age_days * 86_400
        self._images_dir = Path(images_dir) if images_dir is not None else None
        self._max_image_bytes = max_image_bytes

    @classmethod
    def create(cls, settings: Settings) -> "Engine":
        """Build an engine with the real store, index, and pasteboard."""
        settings.ensure_dirs()
        return cls(
            store=ClipStore(settings.db_path, max_preview=settings.max_preview),
            index=SemanticIndex(
                settings.chroma_dir,
                settings.collection,
                max_distance=settings.search_max_distance,
            ),
            pasteboard=Pasteboard(),
            max_items=settings.max_items,
            max_age_days=settings.max_age_days,
            image_max_age_days=settings.image_max_age_days,
            images_dir=settings.images_dir,
            max_image_bytes=settings.max_image_bytes,
        )

    async def save_clip(
        self,
        text: str,
        *,
        source_app: str | None = None,
        source_bundle_id: str | None = None,
    ) -> Clip | None:
        """Store *text* and index it. Returns the clip, or ``None`` if ignored.

        Whitespace-only clips are dropped. Content seen before is bumped to the
        top instead of duplicated, and needs no re-indexing.
        """
        if not text.strip():
            return None

        clip, is_new = self._store.upsert(
            text,
            detect_kind(text),
            self._now(),
            source_app=source_app,
            source_bundle_id=source_bundle_id,
        )
        if is_new:
            await self._in_index(self._index.add, clip.id, text)
            await self._prune()
        return clip

    async def save_image(
        self,
        data: bytes,
        size: tuple[int, int],
        *,
        source_app: str | None = None,
        source_bundle_id: str | None = None,
    ) -> Clip | None:
        """Store PNG *data* as an image clip. Returns the clip, or ``None``.

        The bytes land in the images directory under a content-hash filename;
        the clip row holds only that path, so re-copying the same image dedups
        through the ordinary content-hash path. Images are never indexed for
        search — the text embedder can't represent them.
        """
        if self._images_dir is None or not data:
            return None
        if len(data) > self._max_image_bytes:
            log.info(
                "skipping image clip: %s exceeds the %s capture cap",
                human_size(len(data)), human_size(self._max_image_bytes),
            )
            return None

        digest = hashlib.sha256(data).hexdigest()
        path = self._images_dir / f"{digest[:32]}.png"
        if not path.exists():
            self._images_dir.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

        width, height = size
        clip, is_new = self._store.upsert(
            str(path),
            ClipKind.IMAGE,
            self._now(),
            preview=f"Image {width}×{height} · {human_size(len(data))}",
            source_app=source_app,
            source_bundle_id=source_bundle_id,
        )
        if is_new:
            await self._prune()
        return clip

    async def search(
        self, query: str, limit: int = 20, kind: ClipKind | None = None
    ) -> list[Clip]:
        """Hybrid search: exact substring hits first, then semantic matches.

        Embeddings find "that postgres query" but miss verbatim tokens (ids,
        hashes, partial URLs); a substring scan is the exact opposite. Exact
        hits lead (newest first), semantic hits fill the remainder, deduped by
        id and capped at *limit*. *kind* narrows both halves to one category.
        """
        if not query.strip():
            return self.recent(limit, kind)
        exact = self._store.search_text(query, limit, kind)
        ids = await self._in_index(self._index.query, query, limit)
        semantic = self._store.get_many(ids)
        if kind is not None:
            semantic = [clip for clip in semantic if clip.kind == kind]
        seen = {clip.id for clip in exact}
        merged = exact + [clip for clip in semantic if clip.id not in seen]
        return merged[:limit]

    def recent(self, limit: int = 50, kind: ClipKind | None = None) -> list[Clip]:
        """Most recently used clips — no embedding needed."""
        return self._store.recent(limit, kind)

    def copy_to_clipboard(self, clip_id: int) -> Clip | None:
        """Put a stored clip back on the system clipboard for pasting.

        Image clips reload their PNG from disk; text goes back as a string.
        The write bumps the pasteboard's change count; the watcher will see it,
        but dedup turns that into a harmless ``copied_at`` bump of the same row.
        """
        clip = self._store.get(clip_id)
        if clip is None:
            return None
        if clip.kind is ClipKind.IMAGE:
            try:
                data = Path(clip.content).read_bytes()
            except OSError:
                log.warning("image file missing for clip #%d: %s", clip_id, clip.content)
                return None
            self._pasteboard.set_image_png(data)
        else:
            self._pasteboard.set_text(clip.content)
        self._store.bump(clip_id, self._now())
        return clip

    async def delete(self, clip_id: int) -> bool:
        """Remove a clip from both the store and the index."""
        removed = self._store.delete(clip_id)
        if removed:
            await self._in_index(self._index.delete, clip_id)
            self._gc_image_files()
        return removed

    async def clear_all(self) -> int:
        """Clear history, keeping pinned clips. Returns the number removed.

        Pinned clips stay, so we de-index only the rows the store actually
        deleted rather than resetting the whole index.
        """
        removed = self._store.clear()
        for clip_id in removed:
            await self._in_index(self._index.delete, clip_id)
        self._gc_image_files()
        log.info("cleared %d clips (pinned kept)", len(removed))
        return len(removed)

    def set_pin(self, clip_id: int, pinned: bool) -> bool:
        """Pin or unpin a clip so it sorts to the top and survives clearing."""
        return self._store.set_pinned(clip_id, pinned)

    async def _prune(self) -> None:
        """Enforce retention limits, de-indexing whatever the store dropped."""
        if (
            self._max_items <= 0
            and self._max_age_seconds <= 0
            and self._image_max_age_seconds <= 0
        ):
            return
        removed = self._store.prune(
            max_items=self._max_items,
            max_age_seconds=self._max_age_seconds,
            image_max_age_seconds=self._image_max_age_seconds,
            now=self._now(),
        )
        for clip_id in removed:
            await self._in_index(self._index.delete, clip_id)
        if removed:
            self._gc_image_files()
            log.info("pruned %d clip(s) past retention limit", len(removed))

    def _gc_image_files(self) -> None:
        """Delete PNG files whose clip rows are gone.

        Run after anything that removes rows. Comparing the directory against
        the live rows (instead of tracking per-deletion paths) is self-healing:
        files orphaned by an old crash get cleaned up too.
        """
        if self._images_dir is None or not self._images_dir.is_dir():
            return
        live = set(self._store.image_paths())
        for file in self._images_dir.glob("*.png"):
            if str(file) not in live:
                file.unlink(missing_ok=True)

    async def rebuild_index(self) -> int:
        """Recreate the index from the store. Returns the number of clips indexed."""
        await self._in_index(self._index.reset)
        indexed = 0
        for clip in self._store.get_many(self._store.all_ids()):
            if clip.kind is ClipKind.IMAGE:
                continue  # images aren't text-embeddable; they live outside search
            await self._in_index(self._index.add, clip.id, clip.content)
            indexed += 1
        log.info("rebuilt index from %d clips", indexed)
        return indexed

    @property
    def pasteboard(self) -> Pasteboard:
        """The system pasteboard, shared with the watcher."""
        return self._pasteboard

    def close(self) -> None:
        self._store.close()

    async def _in_index(self, fn, *args):
        """Run an index operation off the event loop, serialised per client."""
        loop = asyncio.get_running_loop()

        def call():
            with self._index_lock:
                return fn(*args)

        return await loop.run_in_executor(None, call)
