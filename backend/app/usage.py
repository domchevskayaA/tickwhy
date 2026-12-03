"""Limits on AI analyses, which cost money per run (several Claude calls each).

- per visitor (IP): at most `analyze_limit_per_hour` fresh analyses per hour
- whole site: at most `analyze_limit_per_day` fresh analyses per UTC day

Cached results (see main.py) don't count. With Postgres configured, the counts
are shared by all API replicas; otherwise (or if Postgres is unavailable) they
are kept in this process.
"""

import logging
import time
from collections import defaultdict, deque
from datetime import datetime, timezone

from app import db
from app.config import get_settings

log = logging.getLogger("tickwhy.usage")

DAILY_LIMIT_MESSAGE = "The daily limit for AI analyses has been reached. Please try again tomorrow."


def _hourly_limit_message(count: int, wait_seconds: float) -> str:
    wait_min = int(wait_seconds / 60) + 1
    return f"You've run {count} AI analyses in the last hour. Try again in about {wait_min} min."


async def try_start_analysis(ip: str) -> str | None:
    """Record an analysis for `ip`, or return why it isn't allowed right now."""
    if db.pool is not None:
        try:
            return await _try_shared(ip)
        except db.ERRORS as exc:
            log.warning("Shared AI usage limits unavailable, using local counts: %s", exc)
    return _try_local(ip)


async def _try_shared(ip: str) -> str | None:
    settings = get_settings()
    async with db.pool.acquire() as conn, conn.transaction():
        # One check-and-record at a time across replicas.
        await conn.execute("SELECT pg_advisory_xact_lock(hashtext('ai_usage'))")
        if settings.analyze_limit_per_day:
            today = await conn.fetchval(
                "SELECT count(*) FROM ai_usage WHERE at >= date_trunc('day', now(), 'UTC')"
            )
            if today >= settings.analyze_limit_per_day:
                return DAILY_LIMIT_MESSAGE
        if settings.analyze_limit_per_hour:
            row = await conn.fetchrow(
                "SELECT count(*) AS n, extract(epoch FROM min(at) + interval '1 hour' - now())::float8 AS wait "
                "FROM ai_usage WHERE ip = $1 AND at > now() - interval '1 hour'",
                ip,
            )
            if row["n"] >= settings.analyze_limit_per_hour:
                return _hourly_limit_message(row["n"], row["wait"])
        await conn.execute("INSERT INTO ai_usage (ip, at) VALUES ($1, now())", ip)
        return None


_per_ip: dict[str, deque[float]] = defaultdict(deque)
_day = ""
_day_count = 0


def _try_local(ip: str) -> str | None:
    global _day, _day_count
    settings = get_settings()
    now = time.monotonic()

    today = datetime.now(timezone.utc).date().isoformat()
    if today != _day:
        _day, _day_count = today, 0
    if settings.analyze_limit_per_day and _day_count >= settings.analyze_limit_per_day:
        return DAILY_LIMIT_MESSAGE

    calls = _per_ip[ip]
    while calls and now - calls[0] >= 3600:
        calls.popleft()
    if settings.analyze_limit_per_hour and len(calls) >= settings.analyze_limit_per_hour:
        return _hourly_limit_message(len(calls), 3600 - (now - calls[0]))

    calls.append(now)
    _day_count += 1
    return None
