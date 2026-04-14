"""Thread-safe circuit breaker for external API calls.

States:
- CLOSED: requests flow through normally; failures are counted.
- OPEN: requests are rejected immediately (fail-fast); after cooldown,
  transitions to HALF_OPEN.
- HALF_OPEN: a single probe request is allowed; if it succeeds, the
  breaker resets to CLOSED; if it fails, it returns to OPEN.

Usage::

    from services.circuit_breaker import circuit_breaker

    breaker = circuit_breaker("openai-embedding")

    @breaker
    def call_api():
        ...

Or as a context guard::

    with breaker.guard():
        client.embeddings.create(...)
"""

import logging
import threading
import time
from enum import Enum
from functools import wraps

logger = logging.getLogger(__name__)


class CircuitState(Enum):
    CLOSED = "closed"
    OPEN = "open"
    HALF_OPEN = "half_open"


class CircuitBreakerOpen(Exception):
    """Raised when the circuit breaker is open and rejecting calls."""

    def __init__(self, name: str, remaining_seconds: float):
        self.name = name
        self.remaining_seconds = remaining_seconds
        super().__init__(
            f"Circuit breaker '{name}' is OPEN — retry after {remaining_seconds:.0f}s"
        )


class CircuitBreaker:
    """Thread-safe circuit breaker with configurable thresholds.

    Parameters
    ----------
    name : str
        Identifier for logging.
    failure_threshold : int
        Consecutive failures before opening the circuit (default: 5).
    cooldown_seconds : float
        Seconds the circuit stays OPEN before allowing a probe (default: 60).
    """

    def __init__(
        self,
        name: str,
        failure_threshold: int = 5,
        cooldown_seconds: float = 60.0,
    ):
        self.name = name
        self.failure_threshold = failure_threshold
        self.cooldown_seconds = cooldown_seconds

        self._lock = threading.Lock()
        self._state = CircuitState.CLOSED
        self._failure_count = 0
        self._last_failure_time: float = 0.0

    @property
    def state(self) -> CircuitState:
        with self._lock:
            if self._state == CircuitState.OPEN:
                if time.monotonic() - self._last_failure_time >= self.cooldown_seconds:
                    self._state = CircuitState.HALF_OPEN
                    logger.info(
                        "Circuit breaker %s: OPEN → HALF_OPEN (cooldown expired)",
                        self.name,
                    )
            return self._state

    def record_success(self) -> None:
        with self._lock:
            if self._state == CircuitState.HALF_OPEN:
                logger.info(
                    "Circuit breaker %s: HALF_OPEN → CLOSED (probe succeeded)",
                    self.name,
                )
            self._failure_count = 0
            self._state = CircuitState.CLOSED

    def record_failure(self) -> None:
        with self._lock:
            self._failure_count += 1
            self._last_failure_time = time.monotonic()
            if self._failure_count >= self.failure_threshold:
                if self._state != CircuitState.OPEN:
                    logger.warning(
                        "Circuit breaker %s: → OPEN after %d consecutive failures "
                        "(cooldown: %ds)",
                        self.name,
                        self._failure_count,
                        self.cooldown_seconds,
                    )
                self._state = CircuitState.OPEN

    def _check_state(self) -> None:
        """Raise ``CircuitBreakerOpen`` if the breaker is OPEN."""
        current = self.state  # triggers OPEN→HALF_OPEN transition if cooldown expired
        if current == CircuitState.OPEN:
            remaining = self.cooldown_seconds - (
                time.monotonic() - self._last_failure_time
            )
            raise CircuitBreakerOpen(self.name, max(0, remaining))

    class _Guard:
        """Context manager for wrapping a single call."""

        def __init__(self, breaker: "CircuitBreaker"):
            self._breaker = breaker

        def __enter__(self):
            self._breaker._check_state()
            return self

        def __exit__(self, exc_type, exc_val, exc_tb):
            if exc_type is None:
                self._breaker.record_success()
            else:
                self._breaker.record_failure()
            return False  # don't suppress the exception

    def guard(self) -> _Guard:
        """Return a context manager that tracks success/failure."""
        return self._Guard(self)

    def __call__(self, func):
        """Use as a decorator: wraps the function with circuit breaker logic."""

        @wraps(func)
        def wrapper(*args, **kwargs):
            self._check_state()
            try:
                result = func(*args, **kwargs)
            except Exception:
                self.record_failure()
                raise
            else:
                self.record_success()
                return result

        return wrapper


# ---------------------------------------------------------------------------
# Named circuit breakers (shared across invocations within a process)
# ---------------------------------------------------------------------------
_breakers: dict[str, CircuitBreaker] = {}
_breakers_lock = threading.Lock()


def circuit_breaker(
    name: str,
    failure_threshold: int = 5,
    cooldown_seconds: float = 60.0,
) -> CircuitBreaker:
    """Get or create a named circuit breaker (singleton per name)."""
    if name not in _breakers:
        with _breakers_lock:
            if name not in _breakers:
                _breakers[name] = CircuitBreaker(
                    name=name,
                    failure_threshold=failure_threshold,
                    cooldown_seconds=cooldown_seconds,
                )
    return _breakers[name]
