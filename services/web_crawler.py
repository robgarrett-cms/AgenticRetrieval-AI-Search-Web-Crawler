import logging
import os

import httpx

logger = logging.getLogger(__name__)


class ContentTooLargeError(Exception):
    """Raised when the URL content exceeds the maximum allowed size."""

    def __init__(self, url: str, content_length: int, max_size: int) -> None:
        self.url = url
        self.content_length = content_length
        self.max_size = max_size
        super().__init__(
            f"Content at {url} is {content_length} bytes, exceeds max {max_size} bytes"
        )


def fetch_url(url: str) -> str:
    """Fetch URL content via httpx with configurable timeout, User-Agent, and size guard."""
    timeout_seconds = int(os.environ.get("URL_FETCH_TIMEOUT_SECONDS", "30"))
    max_content_size = int(os.environ.get("MAX_CONTENT_SIZE_BYTES", "5242880"))
    user_agent = os.environ.get("USER_AGENT", "AgenticRetrieval-WebCrawler/1.0")

    with httpx.Client(
        timeout=timeout_seconds,
        follow_redirects=True,
        headers={"User-Agent": user_agent},
    ) as client:
        with client.stream("GET", url) as response:
            response.raise_for_status()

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
