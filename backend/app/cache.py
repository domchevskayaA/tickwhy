"""TTL cache: this process's memory, backed by Postgres when it's configured.

Reads check memory first, then Postgres, so a value loaded by one API replica
is reused by the others. Values must be JSON-serializable.
"""

import asyncio
import json
import logging
import time
from collections.abc import Awaitable, Callable
from typing import Any

from app import db

log = logging.getLogger("tickwhy.cache")

_MISS = object()
_store: dict[str, tuple[float, Any]] = {}  # key -> (expires at, unix time; value)
_locks: dict[str, asyncio.Lock] = {}


async def get(key: str) -> Any | None:
    value = await _lookup(key)
    return None if value is _MISS else value


async def put(key: str, ttl: float, value: Any) -> None:
    _store[key] = (time.time() + ttl, value)
    if db.pool is None:
        return
    try:
        await db.pool.execute(
            """
            INSERT INTO cache (key, value, expires_at)
            VALUES ($1, $2, now() + $3 * interval '1 second')
            ON CONFLICT (key) DO UPDATE SET value = excluded.value, expires_at = excluded.expires_at
            """,
            key,
            json.dumps(value, default=str),
            float(ttl),
        )
    except db.ERRORS as exc:
        log.warning("Cache write to Postgres failed for %s: %s", key, exc)


async def cached(key: str, ttl: float, loader: Callable[[], Awaitable[Any]]) -> Any:
    """Return a cached value, loading it at most once concurrently per key (per replica)."""
    hit = _store.get(key)
    if hit and hit[0] > time.time():
        return hit[1]
    lock = _locks.setdefault(key, asyncio.Lock())
    async with lock:
        value = await _lookup(key)
        if value is not _MISS:
            return value
        value = await loader()
        await put(key, ttl, value)
        return value


async def _lookup(key: str) -> Any:
    hit = _store.get(key)
    if hit and hit[0] > time.time():
        return hit[1]
    if db.pool is None:
        return _MISS
    try:
        row = await db.pool.fetchrow(
            "SELECT value, extract(epoch FROM expires_at)::float8 AS expires FROM cache "
            "WHERE key = $1 AND expires_at > now()",
            key,
        )
    except db.ERRORS as exc:
        log.warning("Cache read from Postgres failed for %s: %s", key, exc)
        return _MISS
    if row is None:
        return _MISS
    value = json.loads(row["value"])
    _store[key] = (row["expires"], value)
    return value
