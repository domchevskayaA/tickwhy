import asyncio
import logging
import time
from collections import deque

from app import db

log = logging.getLogger("tickwhy.ratelimit")


class RateLimiter:
    """Sliding-window limiter: at most `per_minute` acquisitions in any 60 seconds.

    Waiters are served in order, so a burst (e.g. 11 sector ETFs) queues up
    instead of tripping the provider's per-minute limit. With Postgres
    configured, the window is shared by all API replicas (keyed by `name`);
    otherwise, or if Postgres is unavailable, it's kept in this process.
    """

    def __init__(self, name: str, per_minute: int):
        self.name = name
        self.per_minute = max(1, per_minute)
        self._calls: deque[float] = deque()
        self._lock = asyncio.Lock()

    async def acquire(self) -> None:
        async with self._lock:
            while True:
                wait = await self._try_shared() if db.pool is not None else None
                if wait is None:  # no Postgres, or it failed
                    wait = self._try_local()
                if wait == 0:
                    return
                await asyncio.sleep(wait + 0.05)

    async def _try_shared(self) -> float | None:
        """Take a slot in the shared window: 0 if taken, else seconds to wait.

        None means Postgres is unavailable and the caller should use the local window.
        """
        try:
            async with db.pool.acquire() as conn, conn.transaction():
                # Serializes this limiter across replicas for the length of the transaction.
                await conn.execute("SELECT pg_advisory_xact_lock(hashtext($1))", f"rate:{self.name}")
                await conn.execute(
                    "DELETE FROM rate_events WHERE name = $1 AND at <= clock_timestamp() - interval '1 minute'",
                    self.name,
                )
                row = await conn.fetchrow(
                    "SELECT count(*) AS n, "
                    "extract(epoch FROM min(at) + interval '1 minute' - clock_timestamp())::float8 AS wait "
                    "FROM rate_events WHERE name = $1",
                    self.name,
                )
                if row["n"] < self.per_minute:
                    await conn.execute(
                        "INSERT INTO rate_events (name, at) VALUES ($1, clock_timestamp())", self.name
                    )
                    return 0
                return max(row["wait"], 0.0)
        except db.ERRORS as exc:
            log.warning("Shared rate limiter %s unavailable, using the local one: %s", self.name, exc)
            return None

    def _try_local(self) -> float:
        now = time.monotonic()
        while self._calls and now - self._calls[0] >= 60:
            self._calls.popleft()
        if len(self._calls) < self.per_minute:
            self._calls.append(now)
            return 0
        return 60 - (now - self._calls[0])
