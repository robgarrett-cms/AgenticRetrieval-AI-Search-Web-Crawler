import logging
import os
import threading

import httpx

logger = logging.getLogger(__name__)

_http_client: httpx.Client | None = None
_http_lock = threading.Lock()


def _get_http_client() -> httpx.Client:
    global _http_client
    if _http_client is None:
        with _http_lock:
            if _http_client is None:
                timeout_seconds = int(os.environ.get("URL_FETCH_TIMEOUT_SECONDS", "30"))
                user_agent = os.environ.get("USER_AGENT", "AgenticRetrieval-WebCrawler/1.0")
                _http_client = httpx.Client(
                    timeout=timeout_seconds,
                    follow_redirects=True,
                    headers={"User-Agent": user_agent},
                )
    return _http_client


class ContentTooLargeError(Exception):
    """Raised when the URL content exceeds the maximum allowed size."""

    def __init__(self, url: str, content_length: int, max_size: int) -> None:
        self.url = url
        self.content_length = content_length
        self.max_size = max_size
        super().__init__(
            f"Content at {url} is {content_length} bytes, exceeds max {max_size} bytes"
        )


class NonHtmlContentError(Exception):
    """Raised when the URL serves non-HTML content."""

    def __init__(self, url: str, content_type: str) -> None:
        self.url = url
        self.content_type = content_type
        super().__init__(
            f"Non-HTML content at {url}: {content_type}"
        )


def fetch_url(url: str) -> str:
    """Fetch URL content via httpx with configurable timeout, User-Agent, and size guard."""
    max_content_size = int(os.environ.get("MAX_CONTENT_SIZE_BYTES", "5242880"))
    client = _get_http_client()

    with client.stream("GET", url) as response:
        response.raise_for_status()

        # Reject non-HTML content types
        content_type = response.headers.get("content-type", "")
        if content_type and "text/html" not in content_type.lower():
            raise NonHtmlContentError(url, content_type)

        content_length_header = response.headers.get("content-length")
        if content_length_header and int(content_length_header) > max_content_size:
            raise ContentTooLargeError(
                url, int(content_length_header), max_content_size
            )

        chunks: list[bytes] = []
        total_size = 0
        for chunk in response.iter_bytes(chunk_size=8192):
            total_size += len(chunk)
            if total_size > max_content_size:
                raise ContentTooLargeError(url, total_size, max_content_size)
            chunks.append(chunk)

        html = b"".join(chunks).decode("utf-8", errors="replace")

    logger.info(
        "URL fetched successfully",
        extra={"url": url, "content_length": len(html)},
    )
    return html
