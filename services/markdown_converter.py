import hashlib
import logging
import re
from urllib.parse import urlparse

from bs4 import BeautifulSoup
from markdownify import markdownify as md

logger = logging.getLogger(__name__)

_TAGS_TO_STRIP = ["script", "style", "nav", "footer", "header"]


def convert_html_to_markdown(html: str) -> tuple[str, str | None]:
    """Convert HTML to markdown, stripping boilerplate tags.

    Returns (markdown_content, page_title).
    """
    soup = BeautifulSoup(html, "html.parser")

    title_tag = soup.find("title")
    page_title = title_tag.get_text(strip=True) if title_tag else None

    for tag_name in _TAGS_TO_STRIP:
        for tag in soup.find_all(tag_name):
            tag.decompose()

    body = soup.find("body")
    html_to_convert = str(body) if body else str(soup)

    markdown_content = md(html_to_convert, heading_style="ATX", strip=["img"])
    markdown_content = re.sub(r"\n{3,}", "\n\n", markdown_content).strip()

    logger.info(
        "HTML converted to markdown",
        extra={"title": page_title, "markdown_length": len(markdown_content)},
    )

    return markdown_content, page_title


def url_to_blob_name(url: str) -> str:
    """Convert a URL to a deterministic, sanitized blob name ending in .md."""
    parsed = urlparse(url)
    path = parsed.path.strip("/")
    raw_name = f"{parsed.netloc}-{path}" if path else parsed.netloc

    # Include query parameters to distinguish pages like ?page=0 vs ?page=2
    if parsed.query:
        raw_name = f"{raw_name}-{parsed.query}"

    sanitized = re.sub(r"[^a-zA-Z0-9._-]", "-", raw_name)
    sanitized = re.sub(r"-{2,}", "-", sanitized).strip("-")

    blob_name = f"{sanitized}.md"

    if len(blob_name) > 1024:
        url_hash = hashlib.sha256(url.encode()).hexdigest()[:16]
        blob_name = f"{url_hash}.md"

    return blob_name
