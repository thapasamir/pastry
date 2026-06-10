"""Pastry's local engine: clipboard capture, storage, and semantic search.

The engine runs as a small background daemon. It watches the macOS clipboard,
stores everything copied in SQLite, indexes it for semantic search with
ChromaDB, and answers queries from the Swift UI over a local Unix socket.

Public surface is the :class:`~engine.engine.Engine` facade; everything else is
an implementation detail it wires together.
"""
from __future__ import annotations

__version__ = "0.1.0"
