"""Domain types shared across the engine.

A :class:`Clip` is one thing the user copied. The store owns persistence, the
index owns search, but both speak in terms of this record. Keeping it free of
SQLite/Chroma details means the UI protocol can serialise it directly.
"""
from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from enum import StrEnum


class ClipKind(StrEnum):
    """A coarse content category, used for icons/filtering in the UI."""

    TEXT = "text"
    URL = "url"
    EMAIL = "email"
    COLOR = "color"
    CODE = "code"
    # For IMAGE clips, ``content`` is the path of a PNG under the data dir's
    # images/ folder (named by content hash), not the bytes themselves.
    IMAGE = "image"


# Anchored so a value only matches when it is the *entire* clip, not merely
# contained in it (a paragraph mentioning a URL is still TEXT).
_URL_RE = re.compile(r"https?://\S+$", re.IGNORECASE)
_EMAIL_RE = re.compile(r"[^@\s]+@[^@\s]+\.[^@\s]+$")
_COLOR_RE = re.compile(r"#(?:[0-9a-f]{3}|[0-9a-f]{6})$", re.IGNORECASE)

# Tokens that strongly suggest source code rather than prose. Cheap to check and
# good enough to tag obvious snippets; the UI treats CODE as a hint, not a fact.
_CODE_HINTS = (
    "def ", "class ", "import ", "function ", "const ", "return ",
    "SELECT ", "INSERT ", "{", "};", "=>",
)


def detect_kind(text: str) -> ClipKind:
    """Classify *text* with cheap heuristics, defaulting to plain text."""
    stripped = text.strip()
    if _URL_RE.match(stripped):
        return ClipKind.URL
    if _EMAIL_RE.match(stripped):
        return ClipKind.EMAIL
    if _COLOR_RE.match(stripped):
        return ClipKind.COLOR
    if any(hint in stripped for hint in _CODE_HINTS):
        return ClipKind.CODE
    return ClipKind.TEXT


def make_preview(text: str, limit: int) -> str:
    """First non-empty line of *text*, collapsed and capped at *limit* chars."""
    line = next((ln.strip() for ln in text.splitlines() if ln.strip()), "")
    line = re.sub(r"\s+", " ", line)
    if len(line) > limit:
        line = line[: limit - 1].rstrip() + "…"
    return line


def content_hash(text: str) -> str:
    """Stable identity for dedup. Same text copied twice hashes the same."""
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


@dataclass(frozen=True)
class Clip:
    """One stored clipboard entry.

    ``created_at`` is when we first saw it; ``copied_at`` is bumped each time the
    same content is copied again, so recency reflects last use rather than first.
    Both are unix epoch seconds. ``source_app``/``source_bundle_id`` identify the
    frontmost app at first capture (best effort — ``None`` when unknown).
    """

    id: int
    content: str
    preview: str
    kind: ClipKind
    created_at: float
    copied_at: float
    pinned: bool = False
    source_app: str | None = None
    source_bundle_id: str | None = None

    def to_dict(self) -> dict:
        """Plain, JSON-serialisable form sent to the UI over the socket."""
        return {
            "id": self.id,
            "content": self.content,
            "preview": self.preview,
            "kind": str(self.kind),
            "created_at": self.created_at,
            "copied_at": self.copied_at,
            "pinned": self.pinned,
            "source_app": self.source_app,
            "source_bundle_id": self.source_bundle_id,
        }


def human_size(num_bytes: int) -> str:
    """Compact byte count for previews: ``"412 B"``, ``"38 KB"``, ``"2.1 MB"``."""
    if num_bytes < 1024:
        return f"{num_bytes} B"
    if num_bytes < 1024 * 1024:
        return f"{num_bytes / 1024:.0f} KB"
    return f"{num_bytes / (1024 * 1024):.1f} MB"
