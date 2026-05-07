"""Queue Service — enqueue URL messages to Azure Storage Queue."""

import base64
import json
import logging
import os
import threading
from concurrent.futures import ThreadPoolExecutor

from azure.core.exceptions import AzureError
from azure.identity import DefaultAzureCredential
from azure.storage.queue import QueueClient

from models.crawl_models import UrlQueueMessage

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()
_queue_client: QueueClient | None = None
_queue_lock = threading.Lock()

# Parallel send threshold and worker count.
# Below the threshold, sequential is faster than thread-pool overhead.
# Above it, parallel cuts wall-clock by ~Nx where N = workers.
_PARALLEL_SEND_THRESHOLD = 32
_PARALLEL_SEND_WORKERS = int(os.environ.get("QUEUE_SEND_PARALLELISM", "8"))


def _get_queue_client() -> QueueClient:
    """Return a cached QueueClient instance (thread-safe, lazy init)."""
    global _queue_client
    if _queue_client is None:
        with _queue_lock:
            if _queue_client is None:
                account_name = os.environ["STORAGE_ACCOUNT_NAME"]
                queue_url = os.environ.get(
                    "STORAGE_QUEUE_ENDPOINT",
                    f"https://{account_name}.queue.core.windows.net",
                )
                queue_name = os.environ.get("URL_QUEUE_NAME", "url-processing")
                _queue_client = QueueClient(
                    queue_url,
                    queue_name=queue_name,
                    credential=_credential,
                )
    return _queue_client


def _send_one(client: QueueClient, msg: UrlQueueMessage) -> bool:
    """Send a single message; return True on success, False on failure."""
    payload = json.dumps(msg.model_dump())
    encoded = base64.b64encode(payload.encode()).decode()
    try:
        client.send_message(encoded)
        return True
    except AzureError as exc:
        logger.error(
            "Failed to enqueue URL message",
            extra={"url": msg.url, "error": str(exc)},
        )
        return False


def enqueue_url_messages(messages: list[UrlQueueMessage]) -> int:
    """Enqueue URL messages to the url-processing queue.

    Sends sequentially below ``_PARALLEL_SEND_THRESHOLD`` (32 messages) to
    avoid thread-pool overhead, and in parallel above that. The Azure Storage
    QueueClient is thread-safe; sends are independent and idempotent at the
    message level. Returns the count of successfully enqueued messages.
    """
    if not messages:
        return 0

    client = _get_queue_client()

    if len(messages) < _PARALLEL_SEND_THRESHOLD:
        enqueued = sum(1 for msg in messages if _send_one(client, msg))
    else:
        max_workers = min(_PARALLEL_SEND_WORKERS, len(messages))
        with ThreadPoolExecutor(max_workers=max_workers, thread_name_prefix="qsend") as pool:
            results = list(pool.map(lambda m: _send_one(client, m), messages))
        enqueued = sum(1 for ok in results if ok)

    logger.info(
        "URL messages enqueued",
        extra={
            "enqueued_count": enqueued,
            "total_count": len(messages),
            "parallel": len(messages) >= _PARALLEL_SEND_THRESHOLD,
        },
    )
    return enqueued
