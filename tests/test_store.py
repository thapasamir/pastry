"""ClipStore: dedup, recency ordering, hydration, deletion.

These run against a real (temporary) SQLite file and need no clipboard or
embedding dependencies.
"""
from __future__ import annotations

import pytest

from engine.models import ClipKind
from engine.store import ClipStore


@pytest.fixture
def store(tmp_path):
    with ClipStore(tmp_path / "clips.sqlite3", max_preview=50) as s:
        yield s


def test_insert_returns_new_clip(store):
    clip, is_new = store.upsert("hello world", ClipKind.TEXT, now=100.0)
    assert is_new is True
    assert clip.id > 0
    assert clip.content == "hello world"
    assert clip.created_at == clip.copied_at == 100.0


def test_recopy_bumps_existing_instead_of_duplicating(store):
    first, new1 = store.upsert("same", ClipKind.TEXT, now=100.0)
    second, new2 = store.upsert("same", ClipKind.TEXT, now=200.0)

    assert new1 is True and new2 is False
    assert second.id == first.id
    assert second.copied_at == 200.0
    assert second.created_at == 100.0  # first-seen time is preserved
    assert len(store.recent()) == 1


def test_recent_orders_by_last_use(store):
    a, _ = store.upsert("a", ClipKind.TEXT, now=100.0)
    b, _ = store.upsert("b", ClipKind.TEXT, now=200.0)
    store.upsert("a", ClipKind.TEXT, now=300.0)  # re-copy a -> now newest

    order = [clip.id for clip in store.recent()]
    assert order == [a.id, b.id]


def test_get_many_preserves_requested_order(store):
    a, _ = store.upsert("a", ClipKind.TEXT, now=100.0)
    b, _ = store.upsert("b", ClipKind.TEXT, now=101.0)
    c, _ = store.upsert("c", ClipKind.TEXT, now=102.0)

    wanted = [c.id, a.id, b.id]
    assert [clip.id for clip in store.get_many(wanted)] == wanted


def test_get_many_skips_unknown_ids(store):
    a, _ = store.upsert("a", ClipKind.TEXT, now=100.0)
    assert [clip.id for clip in store.get_many([a.id, 9999])] == [a.id]


def test_delete(store):
    clip, _ = store.upsert("doomed", ClipKind.TEXT, now=100.0)
    assert store.delete(clip.id) is True
    assert store.get(clip.id) is None
    assert store.delete(clip.id) is False  # already gone


def test_all_ids_oldest_first(store):
    a, _ = store.upsert("a", ClipKind.TEXT, now=100.0)
    b, _ = store.upsert("b", ClipKind.TEXT, now=101.0)
    assert store.all_ids() == [a.id, b.id]


def test_clear_removes_unpinned_and_returns_ids(store):
    a, _ = store.upsert("a", ClipKind.TEXT, now=100.0)
    b, _ = store.upsert("b", ClipKind.TEXT, now=101.0)

    assert sorted(store.clear()) == sorted([a.id, b.id])
    assert store.recent() == []
    assert store.clear() == []  # idempotent on an empty store


def test_clear_keeps_pinned(store):
    a, _ = store.upsert("keep me", ClipKind.TEXT, now=100.0)
    b, _ = store.upsert("drop me", ClipKind.TEXT, now=101.0)
    store.set_pinned(a.id, True)

    assert store.clear() == [b.id]
    remaining = store.recent()
    assert [c.id for c in remaining] == [a.id]
    assert remaining[0].pinned is True


def test_pinned_clips_sort_first(store):
    a, _ = store.upsert("old pinned", ClipKind.TEXT, now=100.0)
    store.upsert("newer unpinned", ClipKind.TEXT, now=200.0)
    store.set_pinned(a.id, True)

    # Pinned 'a' floats above the newer clip despite its older copied_at.
    assert store.recent()[0].id == a.id


def test_prune_max_items_keeps_newest(store):
    ids = [store.upsert(t, ClipKind.TEXT, now=float(i))[0].id
           for i, t in enumerate(["a", "b", "c", "d", "e"])]

    removed = store.prune(max_items=2, now=100.0)

    assert sorted(removed) == sorted(ids[:3])           # oldest three dropped
    assert [c.preview for c in store.recent()] == ["e", "d"]


def test_prune_keeps_pinned_even_over_limit(store):
    oldest, _ = store.upsert("a", ClipKind.TEXT, now=1.0)
    store.upsert("b", ClipKind.TEXT, now=2.0)
    store.upsert("c", ClipKind.TEXT, now=3.0)
    store.set_pinned(oldest.id, True)

    removed = store.prune(max_items=1, now=100.0)

    # Pinned 'a' is exempt; only the unpinned overflow ('b') is dropped, 'c' kept.
    assert oldest.id not in removed
    kept = {c.preview for c in store.recent()}
    assert "a" in kept and "c" in kept and "b" not in kept


def test_prune_max_age_drops_old_unpinned(store):
    store.upsert("ancient", ClipKind.TEXT, now=0.0)
    store.upsert("fresh", ClipKind.TEXT, now=1_000.0)

    # now=1000, age limit 100s -> "ancient" (t=0) is past it, "fresh" survives.
    removed = store.prune(max_age_seconds=100.0, now=1_000.0)

    assert len(removed) == 1
    assert [c.preview for c in store.recent()] == ["fresh"]


def test_prune_unlimited_is_noop(store):
    store.upsert("a", ClipKind.TEXT, now=1.0)
    assert store.prune(now=100.0) == []  # both limits default to 0 = unlimited


def test_recent_filters_by_kind(store):
    store.upsert("plain prose", ClipKind.TEXT, now=100.0)
    link, _ = store.upsert("https://example.com", ClipKind.URL, now=101.0)

    assert [c.id for c in store.recent(kind=ClipKind.URL)] == [link.id]
    assert len(store.recent()) == 2  # no filter -> everything


def test_search_text_finds_substring_newest_first(store):
    old, _ = store.upsert("deploy key abc123", ClipKind.TEXT, now=100.0)
    new, _ = store.upsert("rotate key abc123 now", ClipKind.TEXT, now=200.0)
    store.upsert("unrelated", ClipKind.TEXT, now=300.0)

    assert [c.id for c in store.search_text("abc123")] == [new.id, old.id]


def test_search_text_is_case_insensitive(store):
    clip, _ = store.upsert("SELECT * FROM users", ClipKind.CODE, now=100.0)
    assert [c.id for c in store.search_text("select * from")] == [clip.id]


def test_search_text_treats_wildcards_literally(store):
    pct, _ = store.upsert("100% done", ClipKind.TEXT, now=100.0)
    store.upsert("100x done", ClipKind.TEXT, now=101.0)

    # '%' must match itself, not act as a LIKE wildcard matching anything.
    assert [c.id for c in store.search_text("100%")] == [pct.id]


def test_search_text_filters_by_kind(store):
    store.upsert("api docs notes", ClipKind.TEXT, now=100.0)
    link, _ = store.upsert("https://api.example.com/docs", ClipKind.URL, now=101.0)

    assert [c.id for c in store.search_text("docs", kind=ClipKind.URL)] == [link.id]
