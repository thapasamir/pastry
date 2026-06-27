"""Semantic search index backed by ChromaDB.

Chroma stores an embedding per clip and answers nearest-neighbour queries. We
use its built-in ``all-MiniLM-L6-v2`` embedder (ONNX, no PyTorch), so Chroma
embeds both stored documents and incoming queries — we only ever hand it text
and integer clip ids.

This class is the single seam for the embedding choice: swap the
``embedding_function`` passed to ``get_or_create_collection`` to move to
sentence-transformers or another model without touching the rest of the engine.

``chromadb`` is imported lazily because it is heavy to import and unnecessary for
CLI commands that never touch search (e.g. ``recent``).
"""
from __future__ import annotations

from pathlib import Path


class SemanticIndex:
    """Vector index over clip text, keyed by clip id."""

    def __init__(
        self,
        chroma_dir: Path | str,
        collection: str,
        *,
        max_distance: float = 0.75,
    ) -> None:
        import chromadb

        from .bundled_model import seed_model_cache

        # When running from the bundled app, make the shipped model available to
        # Chroma's default embedder before it looks for one, so a fresh install
        # works offline. No-op in the source/dev workflow.
        seed_model_cache()

        self._max_distance = max_distance

        # Telemetry off, persistence on; this is a strictly local index.
        self._client = chromadb.PersistentClient(
            path=str(chroma_dir),
            settings=chromadb.Settings(anonymized_telemetry=False),
        )
        self._collection = self._client.get_or_create_collection(
            name=collection,
            metadata={"hnsw:space": "cosine"},
        )

    def add(self, clip_id: int, text: str) -> None:
        """Index *text* under *clip_id* (idempotent via upsert)."""
        self._collection.upsert(ids=[str(clip_id)], documents=[text])

    def query(self, text: str, limit: int) -> list[int]:
        """Return clip ids similar to *text*, best first, within the distance cutoff.

        Chroma ranks by cosine distance and always returns up to *limit* clips;
        we drop any beyond ``max_distance`` so an unmatched query yields nothing
        rather than a list of irrelevant clips.
        """
        result = self._collection.query(query_texts=[text], n_results=limit)
        ids = (result.get("ids") or [[]])[0]
        distances = (result.get("distances") or [[]])[0]
        return [
            int(cid)
            for cid, dist in zip(ids, distances)
            if dist <= self._max_distance
        ]

    def delete(self, clip_id: int) -> None:
        self._collection.delete(ids=[str(clip_id)])

    def reset(self) -> None:
        """Drop and recreate the collection — used before a full rebuild."""
        name = self._collection.name
        self._client.delete_collection(name)
        self._collection = self._client.get_or_create_collection(
            name=name,
            metadata={"hnsw:space": "cosine"},
        )
