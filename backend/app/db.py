"""Optional Postgres for state shared between API replicas.

With DATABASE_URL set, the cache, the data-provider rate limiters and the AI
usage limits live in Postgres, so every replica sees the same values and the
limits apply to the whole site. Without it (local development, one process)
they stay in this process's memory.

If Postgres stops answering while the app is running, each of those falls
back to its in-memory version for that call instead of failing the request.
"""

import asyncio
import logging
import re

import asyncpg

from app.config import get_settings

log = logging.getLogger("tickwhy.db")

# Errors on which callers fall back to memory (and log a warning): Postgres down,
# unreachable, overloaded or slow.
ERRORS = (asyncpg.PostgresError, asyncpg.InterfaceError, OSError, asyncio.TimeoutError)

pool: asyncpg.Pool | None = None

_SCHEMA = """
CREATE TABLE IF NOT EXISTS cache (
    key        text PRIMARY KEY,
    value      text NOT NULL,          -- JSON
    expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS cache_expires_at ON cache (expires_at);

-- One row per data-provider request in the last minute (see ratelimit.py).
CREATE TABLE IF NOT EXISTS rate_events (
    name text NOT NULL,
    at   timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS rate_events_name_at ON rate_events (name, at);

-- One row per fresh AI analysis (see usage.py).
CREATE TABLE IF NOT EXISTS ai_usage (
    ip text NOT NULL,
    at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS ai_usage_at ON ai_usage (at);
CREATE INDEX IF NOT EXISTS ai_usage_ip_at ON ai_usage (ip, at);
"""


async def connect() -> None:
    """Open the pool and create the tables. A no-op without DATABASE_URL.

    Fails loudly on purpose: a replica that can't reach the database it was
    configured with should not start (Nomad restarts it and the deploy shows it).
    """
    global pool
    settings = get_settings()
    if not settings.database_url:
        log.info("DATABASE_URL not set: cache and limits are kept in memory")
        return
    schema = settings.database_schema
    if not re.fullmatch(r"[a-z_][a-z0-9_]*", schema):
        raise ValueError(f"DATABASE_SCHEMA must be a lowercase identifier, got {schema!r}")

    pool = await asyncpg.create_pool(
        settings.database_url,
        # Connections open on demand (and idle ones are kept), so an outage
        # doesn't make the pool retry in the background and flood the logs.
        min_size=0,
        max_size=10,
        # Short, so requests fall back to memory quickly if Postgres hangs.
        timeout=5,
        command_timeout=5,
        server_settings={"search_path": schema, "application_name": "tickwhy-api"},
    )
    async with pool.acquire() as conn, conn.transaction():
        # Replicas start at the same time; let one of them create the schema.
        await conn.execute("SELECT pg_advisory_xact_lock(hashtext('tickwhy:schema'))")
        await conn.execute(f"CREATE SCHEMA IF NOT EXISTS {schema}")
        await conn.execute(_SCHEMA)
    log.info("Shared state in Postgres (schema %s)", schema)


async def close() -> None:
    global pool
    if pool is not None:
        await pool.close()
        pool = None


async def prune_forever(every_seconds: float = 15 * 60) -> None:
    """Delete expired cache entries and old usage rows, periodically."""
    while True:
        await asyncio.sleep(every_seconds)
        if pool is None:
            continue
        try:
            await pool.execute("DELETE FROM cache WHERE expires_at < now()")
            await pool.execute("DELETE FROM rate_events WHERE at < now() - interval '1 minute'")
            await pool.execute("DELETE FROM ai_usage WHERE at < now() - interval '2 days'")
        except ERRORS as exc:
            log.warning("Pruning shared state failed: %s", exc)
