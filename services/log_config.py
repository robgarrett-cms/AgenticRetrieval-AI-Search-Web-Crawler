"""Log configuration service — Rich-formatted structured logging.

Provides a ``StructuredExtraFilter`` that injects ``extra`` dict fields
into the log message *before* any handler processes the record, and a
``configure_logging()`` function that installs ``RichHandler`` as the
sole console handler.

Call ``configure_logging()`` once at application startup (before any
loggers are used) to enable color-coded log levels, syntax-highlighted
tracebacks, and visible structured context across all modules.
"""

import logging
import threading

from rich.console import Console
from rich.logging import RichHandler

# ---------------------------------------------------------------------------
# Thread-local trace context — stores run_id for auto-injection into logs.
# ---------------------------------------------------------------------------
_trace_context = threading.local()


def set_trace_context(run_id: str) -> None:
    """Set the ``run_id`` for the current thread/invocation."""
    _trace_context.run_id = run_id


def clear_trace_context() -> None:
    """Remove the ``run_id`` from the current thread."""
    _trace_context.run_id = None

# ---------------------------------------------------------------------------
# Standard LogRecord attributes (Python 3.11+).  Any attribute on a
# LogRecord that is NOT in this set was injected via the ``extra`` kwarg.
# ---------------------------------------------------------------------------
STANDARD_ATTRS: frozenset[str] = frozenset(
    {
        "name",
        "msg",
        "args",
        "levelname",
        "levelno",
        "pathname",
        "filename",
        "module",
        "exc_info",
        "exc_text",
        "stack_info",
        "lineno",
        "funcName",
        "created",
        "msecs",
        "relativeCreated",
        "thread",
        "threadName",
        "process",
        "processName",
        "message",
        "asctime",
        "taskName",
        "_extra_injected",
    }
)

# Loggers to suppress (noisy Azure SDK + Functions worker internals).
_SUPPRESSED_LOGGERS: tuple[str, ...] = (
    "azure.core.pipeline.policies.http_logging_policy",
    "azure.storage",
    "azure.identity",
    "azure.search",
    "azure_functions_worker",
    "azure.functions",
)


class StructuredExtraFilter(logging.Filter):
    """Filter that appends ``extra`` fields to ``record.msg``.

    Modifies the message in-place so every handler (including rich)
    sees the extra context.
    """

    def filter(self, record: logging.LogRecord) -> bool:
        # Guard: only inject once per record.
        if getattr(record, "_extra_injected", False):
            return True

        # Auto-inject run_id from thread-local trace context (FR-021).
        ctx_run_id = getattr(_trace_context, "run_id", None)
        if ctx_run_id and not hasattr(record, "run_id"):
            record.run_id = ctx_run_id

        # Resolve %-formatting first (e.g. "failed: %s" % exc).
        if record.args:
            try:
                record.msg = record.msg % record.args
                record.args = None
            except (TypeError, ValueError):
                pass

        extra_keys = record.__dict__.keys() - STANDARD_ATTRS
        if extra_keys:
            lines = "\n".join(
                f"   - {k} = {record.__dict__[k]}" for k in sorted(extra_keys)
            )
            record.msg = f"{record.msg}\n{lines}"

        record._extra_injected = True  # noqa: SLF001
        return True  # always allow the record through


def configure_logging() -> None:
    """Replace all root handlers with a single Rich-powered handler.

    1. Remove existing handlers (including the Functions host gRPC handler)
       to eliminate duplicate log lines.
    2. Suppress noisy Azure SDK and Functions worker loggers.
    3. Install ``RichHandler`` with ``StructuredExtraFilter`` as the sole
       console handler — provides color-coded levels, syntax-highlighted
       tracebacks, and inline extra fields.
    """
    root = logging.getLogger()

    # --- Remove ALL existing handlers to prevent duplicate output ---------
    root.handlers.clear()
    for name in list(logging.root.manager.loggerDict.keys()):
        logging.getLogger(name).handlers = []
        logging.getLogger(name).propagate = True

    # --- Suppress noisy loggers -------------------------------------------
    for logger_name in _SUPPRESSED_LOGGERS:
        logging.getLogger(logger_name).setLevel(logging.WARNING)

    # --- RichHandler (sole handler — color + rich tracebacks) -------------
    console = Console(stderr=True, width=120)
    handler = RichHandler(
        console=console,
        rich_tracebacks=True,
        tracebacks_show_locals=False,  # security: no credential leaks
        tracebacks_width=120,
        show_time=True,
        show_path=True,
        markup=False,                  # security: no markup injection via user strings
        log_time_format="[%X]",
    )
    handler.setFormatter(logging.Formatter("%(message)s"))
    handler.addFilter(StructuredExtraFilter())

    root.addHandler(handler)
    root.setLevel(logging.INFO)
