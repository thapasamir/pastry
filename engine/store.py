"""SQLite-backed store for clipboard history — the engine's source of truth.

The ChromaDB index is derived and disposable; this database is authoritative and
can rebuild the index at any time. The connection is shared between the asyncio
loop and any executor threads, so access is guarded by a lock and opened with
``check_same_thread`` off (same approach as nclip's store).
"""
from __future__ import annotations

import sqlite3
import threading
from pathlib import Path

from .models import Clip, ClipKind, content_hash, make_preview

_SCHEMA = """
CREATE TABLE IF NOT EXISTS clips (
    id               INTEGER PRIMARY KEY AUTOINCREMENT,
    content          TEXT NOT NULL,
    kind             TEXT NOT NULL DEFAULT 'text',
    hash             TEXT NOT NULL UNIQUE,
    preview          TEXT NOT NULL,
    created_at       REAL NOT NULL,
    copied_at        REAL NOT NULL,
    pinned           INTEGER NOT NULL DEFAULT 0,
    source_app       TEXT,
    source_bundle_id TEXT
);
CREATE INDEX IF NOT EXISTS idx_clips_copied_at ON clips(copied_at DESC);
"""

_COLUMNS = (
    "id, content, preview, kind, created_at, copied_at, pinned, "
    "source_app, source_bundle_id"
)


class ClipStore:
    """Persist and query clipboard history."""

    def __init__(self, db_path: Path | str, *, max_preview: int = 200) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._max_preview = max_preview
        self._lock = threading.Lock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.executescript(_SCHEMA)
            self._migrate()
            self._conn.commit()

    def _migrate(self) -> None:
        """Bring an older database up to the current schema in place.

        ``CREATE TABLE IF NOT EXISTS`` never adds columns to a table that already
        exists, so a DB from before a column was introduced needs an explicit
        ``ALTER``. Adding a duplicate column raises, which we treat as "already
        migrated".
        """
        for column, ddl in (
            ("pinned", "ALTER TABLE clips ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0"),
            ("source_app", "ALTER TABLE clips ADD COLUMN source_app TEXT"),
            ("source_bundle_id", "ALTER TABLE clips ADD COLUMN source_bundle_id TEXT"),
        ):
            try:
                self._conn.execute(ddl)
            except sqlite3.OperationalError:
                pass  # column already present

    def upsert(
        self,
        content: str,
        kind: ClipKind,
        now: float,
        *,
        preview: str | None = None,
        source_app: str | None = None,
        source_bundle_id: str | None = None,
    ) -> tuple[Clip, bool]:
        """Insert *content*, or bump the existing row if it was seen before.

        Returns ``(clip, is_new)``. Re-copying known content updates its
        ``copied_at`` so it floats to the top of "recent" without creating a
        duplicate — and the caller knows it need not re-index. The original
        source app is kept on a bump (re-copying elsewhere doesn't rewrite it).

        *preview* overrides the derived first-line preview — used by image
        clips, whose content is a file path that would make a useless preview.
        """
        digest = content_hash(content)
        with self._lock:
            existing = self._conn.execute(
                f"SELECT {_COLUMNS} FROM clips WHERE hash = ?", (digest,)
            ).fetchone()
            if existing is not None:
                self._conn.execute(
                    "UPDATE clips SET copied_at = ? WHERE id = ?",
                    (now, existing["id"]),
                )
                self._conn.commit()
                return _row_to_clip({**existing, "copied_at": now}), False

            if preview is None:
                preview = make_preview(content, self._max_preview)
            cursor = self._conn.execute(
                "INSERT INTO clips (content, kind, hash, preview, created_at, "
                "copied_at, source_app, source_bundle_id) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (content, str(kind), digest, preview, now, now,
                 source_app, source_bundle_id),
            )
            self._conn.commit()
            clip = Clip(
                id=cursor.lastrowid,
                content=content,
                preview=preview,
                kind=kind,
                created_at=now,
                copied_at=now,
                pinned=False,
                source_app=source_app,
                source_bundle_id=source_bundle_id,
            )
            return clip, True

    def bump(self, clip_id: int, now: float) -> None:
        """Mark a clip as just-used so it sorts to the top of recent."""
        with self._lock:
            self._conn.execute(
                "UPDATE clips SET copied_at = ? WHERE id = ?", (now, clip_id)
            )
            self._conn.commit()

    def recent(self, limit: int = 50, kind: ClipKind | None = None) -> list[Clip]:
        """Most recently used clips: pinned first, then newest by last use.

        *kind* narrows the list to one content category (the UI's filter chips);
        ``None`` means all kinds.
        """
        where = "WHERE kind = ?" if kind is not None else ""
        params: list = [str(kind)] if kind is not None else []
        params.append(limit)
        with self._lock:
            rows = self._conn.execute(
                f"SELECT {_COLUMNS} FROM clips {where} "
                "ORDER BY pinned DESC, copied_at DESC LIMIT ?",
                params,
            ).fetchall()
        return [_row_to_clip(row) for row in rows]

    def search_text(
        self, query: str, limit: int = 20, kind: ClipKind | None = None
    ) -> list[Clip]:
        """Clips whose content contains *query* literally, newest first.

        The exact-match half of hybrid search: embeddings are good at meaning
        ("that postgres query") but miss verbatim tokens — ids, hashes, partial
        URLs — which a plain substring scan catches. Case-insensitive for ASCII
        (SQLite LIKE semantics); LIKE wildcards in the query are escaped so they
        match literally. Image clips are excluded: their content is a storage
        path whose hash-named filename would match random queries.
        """
        pattern = "%" + _escape_like(query) + "%"
        sql = (
            f"SELECT {_COLUMNS} FROM clips "
            "WHERE kind != 'image' AND content LIKE ? ESCAPE '\\'"
        )
        params: list = [pattern]
        if kind is not None:
            sql += " AND kind = ?"
            params.append(str(kind))
        sql += " ORDER BY copied_at DESC LIMIT ?"
        params.append(limit)
        with self._lock:
            rows = self._conn.execute(sql, params).fetchall()
        return [_row_to_clip(row) for row in rows]

    def set_pinned(self, clip_id: int, pinned: bool) -> bool:
        """Pin or unpin a clip. Returns whether a row was updated."""
        with self._lock:
            cursor = self._conn.execute(
                "UPDATE clips SET pinned = ? WHERE id = ?",
                (1 if pinned else 0, clip_id),
            )
            self._conn.commit()
            return cursor.rowcount > 0

    def get(self, clip_id: int) -> Clip | None:
        with self._lock:
            row = self._conn.execute(
                f"SELECT {_COLUMNS} FROM clips WHERE id = ?", (clip_id,)
            ).fetchone()
        return _row_to_clip(row) if row else None

    def get_many(self, clip_ids: list[int]) -> list[Clip]:
        """Fetch several clips, preserving the order of *clip_ids*.

        Used to hydrate search hits: the index returns ids ranked by relevance
        and we must not let SQLite reorder them.
        """
        if not clip_ids:
            return []
        placeholders = ",".join("?" * len(clip_ids))
        with self._lock:
            rows = self._conn.execute(
                f"SELECT {_COLUMNS} FROM clips WHERE id IN ({placeholders})",
                clip_ids,
            ).fetchall()
        by_id = {row["id"]: _row_to_clip(row) for row in rows}
        return [by_id[cid] for cid in clip_ids if cid in by_id]

    def delete(self, clip_id: int) -> bool:
        """Remove a clip. Returns whether a row was actually deleted."""
        with self._lock:
            cursor = self._conn.execute(
                "DELETE FROM clips WHERE id = ?", (clip_id,)
            )
            self._conn.commit()
            return cursor.rowcount > 0

    def prune(
        self,
        *,
        max_items: int = 0,
        max_age_seconds: float = 0.0,
        image_max_age_seconds: float = 0.0,
        now: float,
    ) -> list[int]:
        """Drop unpinned clips beyond the retention limits. Returns removed ids.

        ``max_items`` keeps at most that many unpinned clips (newest by last use);
        ``max_age_seconds`` drops unpinned clips older than that;
        ``image_max_age_seconds`` is an extra, usually shorter, age cap applied
        to image clips only (they're far bigger on disk than text). Any limit at
        0 means "no limit". Pinned clips are always kept. The caller de-indexes
        the ids and removes orphaned image files.
        """
        with self._lock:
            to_delete: set[int] = set()
            if max_items > 0:
                # LIMIT -1 OFFSET n = every unpinned row past the newest n.
                rows = self._conn.execute(
                    "SELECT id FROM clips WHERE pinned = 0 "
                    "ORDER BY copied_at DESC LIMIT -1 OFFSET ?",
                    (max_items,),
                ).fetchall()
                to_delete.update(row["id"] for row in rows)
            if max_age_seconds > 0:
                rows = self._conn.execute(
                    "SELECT id FROM clips WHERE pinned = 0 AND copied_at < ?",
                    (now - max_age_seconds,),
                ).fetchall()
                to_delete.update(row["id"] for row in rows)
            if image_max_age_seconds > 0:
                rows = self._conn.execute(
                    "SELECT id FROM clips "
                    "WHERE pinned = 0 AND kind = 'image' AND copied_at < ?",
                    (now - image_max_age_seconds,),
                ).fetchall()
                to_delete.update(row["id"] for row in rows)

            if not to_delete:
                return []
            ids = list(to_delete)
            placeholders = ",".join("?" * len(ids))
            self._conn.execute(
                f"DELETE FROM clips WHERE id IN ({placeholders})", ids
            )
            self._conn.commit()
            return ids

    def all_ids(self) -> list[int]:
        """Every clip id, oldest first — used to rebuild the search index."""
        with self._lock:
            rows = self._conn.execute(
                "SELECT id FROM clips ORDER BY id"
            ).fetchall()
        return [row["id"] for row in rows]

    def image_paths(self) -> list[str]:
        """Content (file path) of every image clip — the engine's GC compares
        this against the images directory to find orphaned files."""
        with self._lock:
            rows = self._conn.execute(
                "SELECT content FROM clips WHERE kind = 'image'"
            ).fetchall()
        return [row["content"] for row in rows]

    def clear(self) -> list[int]:
        """Delete all unpinned clips. Returns the ids removed (for de-indexing).

        Pinned clips are deliberately kept — "Clear History" shouldn't wipe the
        ones the user explicitly chose to keep.
        """
        with self._lock:
            rows = self._conn.execute(
                "SELECT id FROM clips WHERE pinned = 0"
            ).fetchall()
            ids = [row["id"] for row in rows]
            self._conn.execute("DELETE FROM clips WHERE pinned = 0")
            self._conn.commit()
            return ids

    def close(self) -> None:
        self._conn.close()

    def __enter__(self) -> "ClipStore":
        return self

    def __exit__(self, *exc) -> None:
        self.close()


def _escape_like(text: str) -> str:
    """Escape LIKE wildcards so user input matches itself, not as a pattern."""
    return (
        text.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
    )


def _row_to_clip(row) -> Clip:
    return Clip(
        id=row["id"],
        content=row["content"],
        preview=row["preview"],
        kind=ClipKind(row["kind"]),
        created_at=row["created_at"],
        copied_at=row["copied_at"],
        pinned=bool(row["pinned"]),
        source_app=row["source_app"],
        source_bundle_id=row["source_bundle_id"],
    )
