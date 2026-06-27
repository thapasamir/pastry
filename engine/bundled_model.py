"""Seed ChromaDB's embedding-model cache from a model shipped inside the app.

ChromaDB's default ``all-MiniLM-L6-v2`` embedder downloads ~80 MB from the
network on first use, into ``~/.cache/chroma/onnx_models/all-MiniLM-L6-v2/onnx``.
The bundled Pastry.app ships that model inside it and points us at it via
``PASTRY_BUNDLED_MODEL`` so a freshly installed app works fully offline: we copy
the model into the cache before Chroma looks for it, and Chroma — which skips the
download whenever all the expected files already exist — never touches the network.

A no-op when the env var is unset (the dev/source workflow, where the first
search downloads the model as usual) or when the cache is already populated.
"""
from __future__ import annotations

import logging
import os
import shutil
from pathlib import Path

log = logging.getLogger(__name__)

# Env var the Swift app sets to the directory holding the model files (the
# "onnx" folder Chroma extracts its tarball into).
BUNDLED_MODEL_ENV = "PASTRY_BUNDLED_MODEL"

# Mirrors chromadb.utils.embedding_functions.ONNXMiniLM_L6_V2: the cache lives
# under the user's home and the embedder treats the model as present (no
# download) only when all of these files exist in the extracted folder.
_MODEL_NAME = "all-MiniLM-L6-v2"
_ONNX_FILES = (
    "config.json",
    "model.onnx",
    "special_tokens_map.json",
    "tokenizer_config.json",
    "tokenizer.json",
    "vocab.txt",
)


def _cache_onnx_dir() -> Path:
    return Path.home() / ".cache" / "chroma" / "onnx_models" / _MODEL_NAME / "onnx"


def seed_model_cache() -> None:
    """Copy the bundled model into Chroma's cache if it isn't already there.

    Safe to call on every engine start: returns immediately once the cache holds
    a complete model, so the ~80 MB copy happens at most once per machine.
    """
    source = os.environ.get(BUNDLED_MODEL_ENV)
    if not source:
        return  # source/dev workflow — let Chroma download on first use

    src = Path(source)
    if not all((src / f).exists() for f in _ONNX_FILES):
        log.warning("PASTRY_BUNDLED_MODEL=%s is missing model files; skipping seed", source)
        return

    dest = _cache_onnx_dir()
    if all((dest / f).exists() for f in _ONNX_FILES):
        return  # already seeded (or user previously downloaded it)

    log.info("seeding embedding model into %s from bundle", dest)
    dest.mkdir(parents=True, exist_ok=True)
    for name in _ONNX_FILES:
        shutil.copyfile(src / name, dest / name)
