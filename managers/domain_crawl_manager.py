"""Domain Crawl Manager — orchestrates BFS-based domain-scoped web crawling."""

import collections
import json
import logging
import os
import time
from datetime import datetime, timezone

import httpx

from models.crawl_models import CrawlConfig, DomainCrawlResult
from services.blob_service import delete_markdown_blob, list_blobs_by_prefix, write_markdown_blob
from services.content_hash_service import compute_content_hash, get_stored_hash
from services.link_discovery_service import discover_links
from services.markdown_converter import convert_html_to_markdown, url_to_blob_name
from services.web_crawler import ContentTooLargeError, fetch_url

logger = logging.getLogger(__name__)


def parse_crawl_config(req_body: dict | None, env: dict[str, str] | None = None) -> list[CrawlConfig]:
    """Build a list of CrawlConfig from request body overrides + environment.

    Falls back to environment variables when *req_body* does not provide a
    value.  *env* defaults to ``os.environ`` when ``None``.
    """
    if env is None:
        env = dict(os.environ)

    domains_json = env.get("CRAWL_DOMAINS", "[]")
    default_domains: list[str] = json.loads(domains_json)
    default_max_depth = int(env.get("CRAWL_MAX_DEPTH", "2"))
    default_delay = float(env.get("CRAWL_DELAY_SECONDS", "1.0"))
    default_max_urls = int(env.get("CRAWL_MAX_URLS", "100"))

    if req_body:
        domains = req_body.get("domains", default_domains)
        max_depth = req_body.get("max_depth", default_max_depth)
        delay_seconds = req_body.get("delay_seconds", default_delay)
        max_urls = req_body.get("max_urls", default_max_urls)
    else:
        domains = default_domains
        max_depth = default_max_depth
        delay_seconds = default_delay
        max_urls = default_max_urls

    configs: list[CrawlConfig] = []
    for seed_url in domains:
        configs.append(
            CrawlConfig(
                seed_url=seed_url,
                max_depth=max_depth,
                delay_seconds=delay_seconds,
                max_urls=max_urls,
            )
        )
    return configs


def crawl_domain(config: CrawlConfig) -> DomainCrawlResult:
    """BFS crawl of a single seed domain.

    Discovers same-domain links, enforces depth/max-URL limits, fetches
    each page, converts to markdown, compares content hash, and stores
    new/changed content.  Returns counters in a ``DomainCrawlResult``.
    """
    result = DomainCrawlResult(domain=config.domain, seed_url=config.seed_url)

    logger.info(
        "Domain crawl started",
        extra={
            "seed_url": config.seed_url,
            "domain": config.domain,
            "max_depth": config.max_depth,
            "max_urls": config.max_urls,
            "delay_seconds": config.delay_seconds,
        },
    )

    queue: collections.deque[tuple[str, int]] = collections.deque()
    queue.append((config.seed_url, 0))
    visited: set[str] = {config.seed_url}
    processed_count = 0
    crawl_was_capped = False

    while queue:
        if processed_count >= config.max_urls:
            crawl_was_capped = True
            logger.info(
                "Max URL cap reached — stopping BFS",
                extra={"domain": config.domain, "max_urls": config.max_urls, "processed": processed_count},
            )
            break

        url, depth = queue.popleft()

        # Enforce crawl delay (skip for first request)
        if processed_count > 0:
            time.sleep(config.delay_seconds)

        # Fetch HTML
        try:
            html = fetch_url(url)
        except (httpx.HTTPStatusError, httpx.TimeoutException, ContentTooLargeError) as exc:
            result.pages_skipped_error += 1
            logger.warning(
                "URL fetch failed — skipping",
                extra={"url": url, "depth": depth, "error": str(exc)},
            )
            continue
        except Exception as exc:
            result.pages_skipped_error += 1
            logger.warning(
                "URL fetch failed — unexpected error",
                extra={"url": url, "depth": depth, "error": str(exc)},
            )
            continue

        # Convert to markdown
        markdown_content, page_title = convert_html_to_markdown(html)

        # Content hash check
        blob_name = url_to_blob_name(url)
        new_hash = compute_content_hash(markdown_content)
        old_hash = get_stored_hash(blob_name)

        if old_hash == new_hash:
            result.pages_skipped_unchanged += 1
            logger.info(
                "URL skipped — content unchanged",
                extra={"url": url, "blob_name": blob_name, "content_hash": new_hash},
            )
        else:
            write_markdown_blob(
                blob_name,
                markdown_content,
                source_url=url,
                content_hash=new_hash,
            )
            result.pages_processed += 1
            logger.info(
                "URL processed and stored",
                extra={
                    "url": url,
                    "blob_name": blob_name,
                    "old_hash": old_hash,
                    "new_hash": new_hash,
                    "title": page_title,
                },
            )

        processed_count += 1
        result.pages_discovered += 1

        # Discover links if within depth limit
        if depth < config.max_depth:
            links = discover_links(html, url, config.domain, config.path_prefix)
            for link in links:
                if link not in visited:
                    visited.add(link)
                    result.pages_discovered += 1

                    queue.append((link, depth + 1))

    # Count URLs that were discovered but not visited (still in visited set beyond processed)
    result.urls_skipped_out_of_scope = 0  # already filtered by discover_links

    # Stale cleanup
    stale_count = cleanup_stale_blobs(config.domain, visited, crawl_was_capped)
    result.pages_deleted_stale = stale_count

    logger.info(
        "Domain crawl completed",
        extra={
            "domain": config.domain,
            "pages_discovered": result.pages_discovered,
            "pages_processed": result.pages_processed,
            "pages_skipped_unchanged": result.pages_skipped_unchanged,
            "pages_skipped_error": result.pages_skipped_error,
            "pages_deleted_stale": result.pages_deleted_stale,
            "crawl_was_capped": crawl_was_capped,
        },
    )
    return result


def cleanup_stale_blobs(
    seed_domain: str,
    discovered_urls: set[str],
    crawl_was_capped: bool,
) -> int:
    """Delete markdown blobs for pages no longer discovered.

    When *crawl_was_capped* is ``True``, stale cleanup is skipped entirely
    because the discovered set is incomplete.
    """
    if crawl_was_capped:
        logger.info(
            "Stale cleanup skipped — max URL cap was reached",
            extra={"domain": seed_domain},
        )
        return 0

    # Build the set of blob names for discovered URLs
    discovered_blob_names: set[str] = set()
    for url in discovered_urls:
        discovered_blob_names.add(url_to_blob_name(url))

    # List existing blobs for this domain
    # url_to_blob_name produces names starting with the netloc (domain)
    prefix = seed_domain.replace(".", "-")
    existing_blobs = list_blobs_by_prefix(prefix)

    deleted = 0
    for blob_name in existing_blobs:
        if blob_name not in discovered_blob_names:
            delete_markdown_blob(blob_name)
            deleted += 1
            logger.info(
                "Stale blob deleted",
                extra={"blob_name": blob_name, "domain": seed_domain},
            )

    logger.info(
        "Stale cleanup completed",
        extra={"domain": seed_domain, "deleted_count": deleted},
    )
    return deleted


def run_crawl(configs: list[CrawlConfig]) -> dict:
    """Execute crawl for all configured domains and return aggregated results."""
    started_at = datetime.now(timezone.utc)
    results: list[dict] = []

    for config in configs:
        domain_result = crawl_domain(config)
        results.append(domain_result.model_dump())

    completed_at = datetime.now(timezone.utc)

    return {
        "status": "completed",
        "started_at": started_at.isoformat(),
        "completed_at": completed_at.isoformat(),
        "results": results,
    }
