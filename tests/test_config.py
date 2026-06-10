"""Settings loading from the shared config.json (retention limits)."""
from __future__ import annotations

import json

from engine.config import DATA_DIR_ENV, Settings


def _write_config(tmp_path, payload) -> None:
    (tmp_path / "config.json").write_text(json.dumps(payload))


def test_defaults_when_no_config(tmp_path, monkeypatch):
    monkeypatch.setenv(DATA_DIR_ENV, str(tmp_path))
    s = Settings.from_env()
    assert s.max_items == 0 and s.max_age_days == 0  # unlimited


def test_reads_retention_from_config(tmp_path, monkeypatch):
    monkeypatch.setenv(DATA_DIR_ENV, str(tmp_path))
    _write_config(tmp_path, {"max_items": 500, "max_age_days": 30})
    s = Settings.from_env()
    assert s.max_items == 500
    assert s.max_age_days == 30


def test_ignores_unknown_and_bad_values(tmp_path, monkeypatch):
    monkeypatch.setenv(DATA_DIR_ENV, str(tmp_path))
    # Extra keys (e.g. the UI's hotkey) and bad types must not break loading.
    _write_config(tmp_path, {"max_items": "lots", "hotkey": {"keyCode": 9}, "max_age_days": -5})
    s = Settings.from_env()
    assert s.max_items == 0 and s.max_age_days == 0  # bad values rejected


def test_malformed_config_falls_back(tmp_path, monkeypatch):
    monkeypatch.setenv(DATA_DIR_ENV, str(tmp_path))
    (tmp_path / "config.json").write_text("{ not json")
    s = Settings.from_env()
    assert s.max_items == 0
