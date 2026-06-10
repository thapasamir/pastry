"""Engine hybrid search: exact substring hits lead, semantic hits fill in.

Runs with a real (temporary) store and a fake index — no ChromaDB, clipboard,
or embedding model required. Async engine calls are driven with ``asyncio.run``
(same approach as the watcher tests) so no async test plugin is needed.
"""
from __future__ import annotations

import asyncio

import pytest

from engine.engine import Engine
from engine.models import ClipKind
from engine.store import ClipStore


class FakeIndex:
    """Returns a canned ranking; records writes so saves can be asserted."""

    def __init__(self) -> None:
        self.ranked: list[int] = []
        self.added: list[int] = []

    def add(self, clip_id: int, text: str) -> None:
        self.added.append(clip_id)

    def query(self, text: str, limit: int) -> list[int]:
        return self.ranked[:limit]

    def delete(self, clip_id: int) -> None:
        pass

    def reset(self) -> None:
        pass


class FakePasteboard:
    def __init__(self) -> None:
        self.text: str | None = None
        self.image: bytes | None = None

    def set_text(self, text: str) -> None:
        self.text = text

    def set_image_png(self, data: bytes) -> None:
        self.image = data


@pytest.fixture
def store(tmp_path):
    with ClipStore(tmp_path / "clips.sqlite3") as s:
        yield s


@pytest.fixture
def index():
    return FakeIndex()


@pytest.fixture
def pasteboard():
    return FakePasteboard()


@pytest.fixture
def engine(store, index, pasteboard, tmp_path):
    return Engine(
        store, index, pasteboard,
        time_fn=lambda: 1_000.0,
        images_dir=tmp_path / "images",
    )


def search(engine: Engine, *args, **kwargs):
    return asyncio.run(engine.search(*args, **kwargs))


def test_search_puts_exact_matches_before_semantic(engine, store, index):
    exact, _ = store.upsert("rotate key abc123", ClipKind.TEXT, now=100.0)
    semantic, _ = store.upsert("postgres credentials", ClipKind.TEXT, now=200.0)
    index.ranked = [semantic.id]

    results = search(engine, "abc123")

    # The substring hit outranks the semantically-similar clip even though the
    # semantic clip is newer.
    assert [c.id for c in results] == [exact.id, semantic.id]


def test_search_dedups_clips_found_by_both_halves(engine, store, index):
    clip, _ = store.upsert("SELECT * FROM users", ClipKind.CODE, now=100.0)
    index.ranked = [clip.id]

    results = search(engine, "SELECT")

    assert [c.id for c in results] == [clip.id]


def test_search_respects_limit_across_both_halves(engine, store, index):
    a, _ = store.upsert("token one", ClipKind.TEXT, now=100.0)
    b, _ = store.upsert("token two", ClipKind.TEXT, now=200.0)
    c, _ = store.upsert("something else", ClipKind.TEXT, now=300.0)
    index.ranked = [c.id]

    results = search(engine, "token", limit=2)

    # Both exact hits fill the budget; the semantic hit is cut by the limit.
    assert [r.id for r in results] == [b.id, a.id]


def test_search_kind_filter_applies_to_semantic_hits(engine, store, index):
    prose, _ = store.upsert("notes about the api", ClipKind.TEXT, now=100.0)
    link, _ = store.upsert("https://api.example.com", ClipKind.URL, now=200.0)
    index.ranked = [prose.id, link.id]

    results = search(engine, "api docs", kind=ClipKind.URL)

    assert [c.id for c in results] == [link.id]


def test_blank_query_falls_back_to_recent_with_filter(engine, store):
    store.upsert("plain text", ClipKind.TEXT, now=100.0)
    link, _ = store.upsert("https://example.com", ClipKind.URL, now=200.0)

    results = search(engine, "   ", kind=ClipKind.URL)

    assert [c.id for c in results] == [link.id]


# --- image clips -------------------------------------------------------------

PNG = b"\x89PNG fake image bytes"


def test_save_image_writes_file_and_clip(engine, store, index):
    clip = asyncio.run(engine.save_image(
        PNG, (640, 480), source_app="Safari", source_bundle_id="com.apple.Safari"
    ))

    assert clip.kind is ClipKind.IMAGE
    assert "640×480" in clip.preview
    assert clip.source_app == "Safari"
    from pathlib import Path
    assert Path(clip.content).read_bytes() == PNG
    assert index.added == []  # images are never text-indexed


def test_save_image_dedups_same_bytes(engine):
    first = asyncio.run(engine.save_image(PNG, (640, 480)))
    second = asyncio.run(engine.save_image(PNG, (640, 480)))
    assert second.id == first.id


def test_save_image_skips_oversized(store, index, pasteboard, tmp_path):
    engine = Engine(
        store, index, pasteboard,
        time_fn=lambda: 1_000.0,
        images_dir=tmp_path / "images",
        max_image_bytes=8,
    )
    assert asyncio.run(engine.save_image(PNG, (640, 480))) is None
    assert store.recent() == []


def test_copy_image_clip_restores_png(engine, pasteboard):
    clip = asyncio.run(engine.save_image(PNG, (640, 480)))
    restored = engine.copy_to_clipboard(clip.id)
    assert restored.id == clip.id
    assert pasteboard.image == PNG
    assert pasteboard.text is None


def test_delete_image_clip_removes_file(engine):
    from pathlib import Path
    clip = asyncio.run(engine.save_image(PNG, (640, 480)))
    path = Path(clip.content)
    assert path.exists()

    assert asyncio.run(engine.delete(clip.id)) is True
    assert not path.exists()  # GC removed the orphaned PNG


def test_image_retention_prunes_only_old_images(store, index, pasteboard, tmp_path):
    now = 10 * 86_400.0  # day 10
    engine = Engine(
        store, index, pasteboard,
        time_fn=lambda: now,
        images_dir=tmp_path / "images",
        image_max_age_days=2,
    )
    from pathlib import Path
    old_text, _ = store.upsert("old text survives", ClipKind.TEXT, now=0.0)
    old_image = asyncio.run(engine.save_image(PNG, (1, 1)))
    # Age the image past the 2-day cap, then trigger pruning via a new clip.
    store.bump(old_image.id, 0.0)
    asyncio.run(engine.save_clip("new clip triggers prune"))

    remaining = {c.id for c in store.recent()}
    assert old_image.id not in remaining       # image past its cap: gone
    assert old_text.id in remaining            # older text: untouched
    assert not Path(old_image.content).exists()  # and its file is GC'd
