"""Queue Service — enqueue URL messages to Azure Storage Queue."""

import base64
import json
import logging
import os
import threading

from azure.core.exceptions import AzureError
from azure.identity import DefaultAzureCredential
from azure.storage.queue import QueueClient

from models.crawl_models import UrlQueueMessage

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()
_queue_client: QueueClient | None = None
_queue_lock = threading.Lock()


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


def enqueue_url_messages(messages: list[UrlQueueMessage]) -> int:
    """Enqueue URL messages to the url-processing queue.

    Each message is serialized to JSON, base64-encoded, and sent sequentially.
    Sequential send is acceptable at ~10ms/msg (300 URLs ~ 3s).
    For >500 URLs, consider parallel sends via ThreadPoolExecutor.

    Returns the count of successfully enqueued messages.
    """
    client = _get_queue_client()
    enqueued = 0

    for msg in messages:
        payload = json.dumps(msg.model_dump())
        encoded = base64.b64encode(payload.encode()).decode()
        try:
            client.send_message(encoded)
            enqueued += 1
        except AzureError as exc:
            logger.error(
                "Failed to enqueue URL message",
                extra={"url": msg.url, "error": str(exc)},
            )

    logger.info(
        "URL messages enqueued",
        extra={"enqueued_count": enqueued, "total_count": len(messages)},
    )
    return enqueued
