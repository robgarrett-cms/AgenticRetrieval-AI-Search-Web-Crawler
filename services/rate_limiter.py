"""Process-wide admission control for AOAI calls.

Two primitives:

- ``TokenBucket`` — refills at a fixed rate; calls block until enough tokens
  are available. Models AOAI's TPM (tokens-per-minute) quota directly.
- ``BoundedSemaphore`` (re-exported from ``threading``) — caps the number of
  concurrent in-flight requests, independent of token cost.

Both are process-global (singletons keyed by name) so all threads in a Python
worker share the same limiter. On Flex Consumption with N workers you get N×
the per-process cap globally — still vastly less than the unbounded fan-out
the EventGrid blob trigger would otherwise produce.
"""
from __future__ import annotations

import logging
import threading
import time

logger = logging.getLogger(__name__)


class TokenBucket:
    """Classic token bucket. Thread-safe. Blocks on ``consume`` when empty.

    Parameters
    ----------
    name : str
        Identifier for logging.
    capacity : float
        Maximum tokens the bucket can hold (burst allowance).
    refill_per_sec : float
        Steady-state refill rate in tokens per second.
    """

    def __init__(self, name: str, capacity: float, refill_per_sec: float):
        self.name = name
        self.capacity = float(capacity)
        self.refill_per_sec = float(refill_per_sec)
        self._tokens = float(capacity)
        self._last = time.monotonic()
        self._lock = threading.Lock()

    def consume(self, n: float) -> float:
        """Block until ``n`` tokens are available, then deduct them.

        Returns the seconds spent waiting (0 if no wait).
        """
        if n <= 0:
            return 0.0
        # Clamp to capacity so an oversized request can still drain over time.
        n = min(n, self.capacity)
        waited = 0.0
        while True:
            with self._lock:
                now = time.monotonic()
                elapsed = now - self._last
                self._tokens = min(
                    self.capacity, self._tokens + elapsed * self.refill_per_sec
                )
                self._last = now
                if self._tokens >= n:
                    self._tokens -= n
                    if waited > 0.5:
                        logger.info(
                            "TokenBucket %s: waited %.1fs for %.0f tokens",
                            self.name, waited, n,
                        )
                    return waited
                # Compute sleep outside the lock.
                wait = (n - self._tokens) / self.refill_per_sec
            time.sleep(wait)
            waited += wait


# ---------------------------------------------------------------------------
# Named singletons (one per limiter name, process-wide).
# ---------------------------------------------------------------------------
_buckets: dict[str, TokenBucket] = {}
_semaphores: dict[str, threading.BoundedSemaphore] = {}
_lock = threading.Lock()


def token_bucket(name: str, capacity: float, refill_per_sec: float) -> TokenBucket:
    """Get or create a named ``TokenBucket`` (singleton per name)."""
    if name not in _buckets:
        with _lock:
            if name not in _buckets:
                _buckets[name] = TokenBucket(name, capacity, refill_per_sec)
    return _buckets[name]


def semaphore(name: str, value: int) -> threading.BoundedSemaphore:
    """Get or create a named ``BoundedSemaphore`` (singleton per name)."""
    if name not in _semaphores:
        with _lock:
            if name not in _semaphores:
                _semaphores[name] = threading.BoundedSemaphore(value=value)
    return _semaphores[name]
