import logging
from urllib.parse import urlparse, urlunparse, urljoin

from bs4 import BeautifulSoup

logger = logging.getLogger(__name__)

_IGNORED_SCHEMES = ("javascript", "mailto", "data", "tel", "ftp")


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
        parsed.path,
        parsed.params,
        parsed.query,
        "",  # strip fragment
    ))
    return normalized


def discover_links(
    html: str,
    base_url: str,
    seed_domain: str,
    seed_path_prefix: str = "",
) -> list[str]:
    """Extract same-domain links from *html*.

    Returns a deduplicated list of normalized absolute URLs that belong to
    *seed_domain* and, when *seed_path_prefix* is non-empty, whose path
    starts with that prefix.
    """
    soup = BeautifulSoup(html, "html.parser")
    seen: set[str] = set()
    results: list[str] = []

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

        if normalized not in seen:
            seen.add(normalized)
            results.append(normalized)

    logger.info(
        "Links discovered",
        extra={
            "base_url": base_url,
            "total_links_found": len(results),
            "seed_domain": seed_domain,
        },
    )
    return results
