"""Kind detection, preview shaping, and dedup hashing."""
from __future__ import annotations

import pytest

from engine.models import (
    ClipKind,
    Clip,
    content_hash,
    detect_kind,
    make_preview,
)


@pytest.mark.parametrize(
    "text, expected",
    [
        ("https://example.com/path?q=1", ClipKind.URL),
        ("jane.doe@example.com", ClipKind.EMAIL),
        ("#ff8800", ClipKind.COLOR),
        ("#abc", ClipKind.COLOR),
        ("SELECT * FROM users WHERE id = 1", ClipKind.CODE),
        ("def handler(): return 1", ClipKind.CODE),
        ("just some ordinary prose", ClipKind.TEXT),
        ("see https://example.com for details", ClipKind.TEXT),  # not the whole clip
    ],
)
def test_detect_kind(text, expected):
    assert detect_kind(text) == expected


def test_make_preview_uses_first_nonempty_line_collapsed():
    text = "\n\n  first   line  \nsecond line\n"
    assert make_preview(text, limit=80) == "first line"


def test_make_preview_truncates_with_ellipsis():
    preview = make_preview("x" * 100, limit=10)
    assert len(preview) == 10
    assert preview.endswith("…")


def test_content_hash_is_stable_and_content_addressed():
    assert content_hash("abc") == content_hash("abc")
    assert content_hash("abc") != content_hash("abd")


def test_clip_to_dict_is_json_friendly():
    clip = Clip(
        id=1,
        content="body",
        preview="body",
        kind=ClipKind.TEXT,
        created_at=1.0,
        copied_at=2.0,
    )
    assert clip.to_dict() == {
        "id": 1,
        "content": "body",
        "preview": "body",
        "kind": "text",
        "created_at": 1.0,
        "copied_at": 2.0,
        "pinned": False,
        "source_app": None,
        "source_bundle_id": None,
    }
