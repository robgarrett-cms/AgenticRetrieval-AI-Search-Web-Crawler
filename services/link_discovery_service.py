import logging
from urllib.parse import urlparse, urlunparse, urljoin

from bs4 import BeautifulSoup

logger = logging.getLogger(__name__)

_IGNORED_SCHEMES = ("javascript", "mailto", "data", "tel", "ftp")

# File extensions that are not HTML pages — skip during link discovery
_NON_HTML_EXTENSIONS = frozenset({
    # Documents
    ".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx",
    ".odt", ".ods", ".odp", ".rtf", ".csv", ".tsv",
    # Media
    ".mp3", ".mp4", ".wav", ".ogg", ".flac", ".aac", ".wma",
    ".avi", ".mov", ".wmv", ".mkv", ".webm", ".flv",
    ".jpg", ".jpeg", ".png", ".gif", ".bmp", ".svg", ".ico",
    ".tiff", ".tif", ".webp", ".avif",
    # Archives
    ".zip", ".tar", ".gz", ".bz2", ".7z", ".rar", ".xz",
    # Executables / binaries
    ".exe", ".msi", ".dmg", ".bin", ".iso", ".dll", ".so",
    # Data / config
    ".json", ".xml", ".yaml", ".yml", ".toml",
    # Other non-HTML
    ".aspx", ".css", ".js", ".woff", ".woff2", ".ttf", ".eot",
    ".swf", ".rss", ".atom",
})


def normalize_url(base_url: str, href: str) -> str | None:
    """Resolve *href* against *base_url*, strip fragments, lowercase scheme/netloc.

    Returns the normalized absolute URL, or ``None`` if the href should be
    discarded (non-http(s) scheme, empty, fragment-only, etc.).
    """
    href = href.strip()
    if not href or href.startswith("#"):
        return None

    for scheme in _IGNORED_SCHEMES:
        if href.lower().startswith(f"{scheme}:"):
            return None

    absolute = urljoin(base_url, href)
    parsed = urlparse(absolute)

    if parsed.scheme not in ("http", "https"):
        return None

    normalized = urlunparse((
        parsed.scheme.lower(),
        parsed.netloc.lower(),
        parsed.path.rstrip("/") or "/",  # normalize trailing slash: /foo/ → /foo, but keep root /
        parsed.params,
        parsed.query,
        "",  # strip fragment
    ))
    return normalized


def _url_path_depth(path: str, base_depth: int = 0) -> int:
    """Count non-empty path segments, offset by *base_depth*."""
    segments = [s for s in path.split("/") if s]
    return len(segments) - base_depth


def _has_non_html_extension(path: str) -> bool:
    """Return True if the URL path ends with a known non-HTML file extension."""
    path_lower = path.lower()
    dot_pos = path_lower.rfind(".")
    if dot_pos != -1:
        ext = path_lower[dot_pos:]
        if ext in _NON_HTML_EXTENSIONS:
            return True
    return False


class DiscoveryResult:
    """Result of link discovery with filter counts."""

    __slots__ = ("urls", "skipped_non_html", "filtered_depth")

    def __init__(self) -> None:
        self.urls: list[str] = []
        self.skipped_non_html: int = 0
        self.filtered_depth: int = 0


def discover_links(
    html: str,
    base_url: str,
    seed_domain: str,
    seed_path_prefix: str = "",
    max_path_depth: int | None = None,
) -> DiscoveryResult:
    """Extract same-domain links from *html*.

    Returns a ``DiscoveryResult`` containing a deduplicated list of
    normalized absolute URLs plus counts of URLs filtered by non-HTML
    extension and by path depth.
    """
    soup = BeautifulSoup(html, "html.parser")
    seen: set[str] = set()
    result = DiscoveryResult()

    # Compute seed prefix depth for relative path depth calculation
    seed_base_depth = len([s for s in seed_path_prefix.split("/") if s]) if seed_path_prefix else 0

    for tag in soup.find_all("a", href=True):
        href = tag["href"]
        normalized = normalize_url(base_url, href)
        if normalized is None:
            continue

        parsed = urlparse(normalized)
        link_domain = parsed.netloc.lower()

        if link_domain != seed_domain:
            continue

        if seed_path_prefix and not parsed.path.startswith(seed_path_prefix):
            continue

        # Non-HTML extension filter
        if _has_non_html_extension(parsed.path):
            result.skipped_non_html += 1
            continue

        # URL path depth filter
        if max_path_depth is not None:
            depth = _url_path_depth(parsed.path, seed_base_depth)
            if depth > max_path_depth:
                result.filtered_depth += 1
                continue

        if normalized not in seen:
            seen.add(normalized)
            result.urls.append(normalized)

    logger.info(
        "Links discovered",
        extra={
            "base_url": base_url,
            "total_links_found": len(result.urls),
            "skipped_non_html": result.skipped_non_html,
            "filtered_depth": result.filtered_depth,
            "seed_domain": seed_domain,
        },
    )
    return result
