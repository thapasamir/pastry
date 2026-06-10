"""Runtime configuration for the engine.

Everything the engine writes lives under a single data directory (``~/.pastry``
by default), so a user can wipe their history by deleting one folder. Paths and
tunables are gathered here rather than scattered as module-level constants.
"""
from __future__ import annotations

import json
import os
from dataclasses import dataclass
from pathlib import Path

DEFAULT_DATA_DIR = Path.home() / ".pastry"

# Override the data directory (handy for tests and isolated profiles).
DATA_DIR_ENV = "PASTRY_DATA_DIR"

# User-editable settings live here, shared with the Swift UI's settings window.
CONFIG_FILE = "config.json"


@dataclass(frozen=True)
class Settings:
    """Resolved paths and tunables for one engine instance."""

    data_dir: Path = DEFAULT_DATA_DIR

    # How often the watcher polls the clipboard. macOS gives no change
    # notification, so polling is the only option; 0.4s is imperceptible while
    # staying cheap.
    poll_interval: float = 0.4

    # Longest preview stored for list display in the UI.
    max_preview: int = 200

    # Name of the ChromaDB collection holding clip embeddings.
    collection: str = "clips"

    # History retention, all user-editable via the settings UI (0 = unlimited).
    # Pinned clips are exempt. Enforced after each new clip is saved.
    max_items: int = 0          # keep at most this many unpinned clips
    max_age_days: int = 0       # drop unpinned clips older than this many days
    # Extra age cap for image clips only — they dwarf text on disk, so users
    # typically keep screenshots for days, not months.
    image_max_age_days: int = 0

    # Images larger than this are not captured at all (a copied RAW photo or
    # huge canvas would bloat the data dir for little recall value).
    max_image_bytes: int = 20 * 1024 * 1024

    # Max cosine distance for a clip to count as a search match. ChromaDB always
    # returns the nearest N clips regardless of relevance, so without a cutoff a
    # query that matches nothing still lists everything. Calibrated against
    # all-MiniLM-L6-v2 on real clips: genuine matches land ≤ ~0.45 and the
    # nearest non-match sits ≥ ~0.79 (gibberish ≥ 0.81), so 0.75 cleanly keeps
    # hits and drops noise — an unmatched query returns nothing. Lower = stricter.
    search_max_distance: float = 0.75

    @classmethod
    def from_env(cls) -> "Settings":
        """Build settings, honouring ``PASTRY_DATA_DIR`` and ``config.json``.

        ``PASTRY_DATA_DIR`` picks the data directory; the user-editable
        ``config.json`` inside it (written by the settings UI) supplies retention
        limits. A missing or malformed config falls back to defaults.
        """
        raw = os.environ.get(DATA_DIR_ENV)
        data_dir = Path(raw).expanduser() if raw else DEFAULT_DATA_DIR
        return cls(data_dir=data_dir, **_load_overrides(data_dir / CONFIG_FILE))

    @property
    def db_path(self) -> Path:
        return self.data_dir / "clips.sqlite3"

    @property
    def chroma_dir(self) -> Path:
        return self.data_dir / "chroma"

    @property
    def images_dir(self) -> Path:
        return self.data_dir / "images"

    @property
    def socket_path(self) -> Path:
        return self.data_dir / "engine.sock"

    @property
    def config_path(self) -> Path:
        return self.data_dir / CONFIG_FILE

    def ensure_dirs(self) -> None:
        """Create the data directory tree if it does not exist yet."""
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.chroma_dir.mkdir(parents=True, exist_ok=True)
        self.images_dir.mkdir(parents=True, exist_ok=True)


def _load_overrides(path: Path) -> dict:
    """Read recognised settings from the JSON config file, ignoring the rest.

    Returns only well-typed values we know about, so a hand-edited or
    UI-written config can carry extra keys (e.g. the hotkey, used by the Swift
    side) without the engine choking on them. Any read/parse error → no overrides.
    """
    try:
        data = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return {}
    if not isinstance(data, dict):
        return {}

    out: dict = {}
    for key in ("max_items", "max_age_days", "image_max_age_days"):
        value = data.get(key)
        if isinstance(value, int) and not isinstance(value, bool) and value >= 0:
            out[key] = value
    return out
