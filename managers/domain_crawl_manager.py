"""Domain Crawl Manager -- orchestrates BFS link discovery and queue fan-out."""

import collections
import json
import logging
import os
import time
import uuid
from datetime import datetime, timezone

from azure.core.exceptions import AzureError, ResourceNotFoundError
import httpx

from models.crawl_models import CrawlConfig, DomainCrawlResult, UrlQueueMessage
from managers.purge_helpers import purge_url_data
from services.blob_service import delete_markdown_blob, list_blobs_by_prefix, read_blob_metadata
from services.link_discovery_service import discover_links
from services.markdown_converter import url_to_blob_name
from services.queue_service import enqueue_url_messages
from services.web_crawler import ContentTooLargeError, NonHtmlContentError, fetch_url
from services.cosmos_service import CosmosLogService
from models.log_models import CrawlConfigLog, RunSummaryLog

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
    default_max_urls = int(env.get("CRAWL_MAX_URLS", "300"))

    if req_body:
        domains = req_body.get("domains", default_domains)
        max_depth = req_body.get("max_depth", default_max_depth)
        max_urls = req_body.get("max_urls", default_max_urls)
    else:
        domains = default_domains
        max_depth = default_max_depth
        max_urls = default_max_urls

    configs: list[CrawlConfig] = []
    for seed_url in domains:
        configs.append(
            CrawlConfig(
                seed_url=seed_url,
                max_depth=max_depth,
                max_urls=max_urls,
            )
        )
    return configs


def crawl_domain(config: CrawlConfig, run_id: str = "", invocation_id: str = "", trace_parent: str = "", trigger_type: str = "manual", schedule_expression: str = "") -> DomainCrawlResult:
    """BFS link discovery for a single seed domain.

    Discovers same-domain links via BFS (fetching HTML for link extraction
    only), enqueues each discovered URL to the processing queue, then runs
    stale cleanup.  Returns discovery counters in a ``DomainCrawlResult``.

    URL processing (fetch, convert, hash check, store) happens
    asynchronously in ``ProcessSingleUrl`` queue workers.
    """
    result = DomainCrawlResult(domain=config.domain, seed_url=config.seed_url)
    discovery_timeout = float(os.environ.get("CRAWL_DISCOVERY_TIMEOUT_SECONDS", "300"))

    logger.info(
        "Domain crawl started",
        extra={
            "seed_url": config.seed_url,
            "domain": config.domain,
            "max_depth": config.max_depth,
            "max_urls": config.max_urls,
            "discovery_timeout": discovery_timeout,
        },
    )

    queue: collections.deque[tuple[str, int]] = collections.deque()
    queue.append((config.seed_url, 0))
    visited: set[str] = {config.seed_url}
    fetched_urls: set[str] = set()
    discovered_count = 0
    crawl_was_capped = False
    start_mono = time.monotonic()

    while queue:
        # Check max URL cap
        if discovered_count >= config.max_urls:
            crawl_was_capped = True
            logger.info(
                "Max URL cap reached -- stopping BFS",
                extra={"domain": config.domain, "max_urls": config.max_urls, "discovered": discovered_count},
            )
            break

        # Check discovery timeout
        elapsed = time.monotonic() - start_mono
        if elapsed > discovery_timeout:
            crawl_was_capped = True
            result.discovery_timed_out = True
            logger.info(
                "Discovery timeout reached -- stopping BFS",
                extra={"domain": config.domain, "elapsed_seconds": round(elapsed, 1), "timeout": discovery_timeout, "discovered": discovered_count},
            )
            break

        url, depth = queue.popleft()

        # Fetch HTML for link extraction only
        try:
            html = fetch_url(url)
        except (httpx.HTTPStatusError, httpx.TimeoutException, ContentTooLargeError, NonHtmlContentError) as exc:
            result.pages_skipped_error += 1
            logger.warning(
                "URL fetch failed -- skipping",
                extra={"url": url, "depth": depth, "error": str(exc)},
            )
            continue
        except (httpx.RequestError, OSError) as exc:
            result.pages_skipped_error += 1
            logger.warning(
                "URL fetch failed -- unexpected error",
                extra={"url": url, "depth": depth, "error": str(exc)},
            )
            continue

        fetched_urls.add(url)
        discovered_count += 1

        # Discover links if within depth limit
        if depth < config.max_depth:
            discovery = discover_links(html, url, config.domain, config.path_prefix, max_path_depth=config.max_depth)
            result.urls_skipped_non_html += discovery.skipped_non_html
            result.urls_filtered_depth += discovery.filtered_depth
            for link in discovery.urls:
                if link not in visited:
                    visited.add(link)
                    queue.append((link, depth + 1))

    result.pages_discovered = len(fetched_urls)

    # --- Pipeline logging: log_run_started (FR-002) ---
    if run_id:
        CosmosLogService.log_run_started(RunSummaryLog(
            id=run_id,
            run_id=run_id,
            invocation_id=invocation_id,
            trace_parent=trace_parent,
            started_at=datetime.now(timezone.utc).isoformat(),
            status="started",
            seed_url=config.seed_url,
            domain=config.domain,
            trigger_type=trigger_type,
            schedule_expression=schedule_expression,
            config=CrawlConfigLog(
                max_depth=config.max_depth,
                max_urls=config.max_urls,
                discovery_timeout=int(discovery_timeout),
            ),
            discovered_urls=list(fetched_urls),
        ))

    # Enqueue only fetched URLs (respects max_urls cap)
    messages = [UrlQueueMessage(url=u, domain=config.domain, run_id=run_id) for u in fetched_urls]
    try:
        result.urls_enqueued = enqueue_url_messages(messages)
    except AzureError as exc:
        logger.error(
            "Queue enqueue failed",
            extra={"domain": config.domain, "error": str(exc)},
        )

    # Stale cleanup uses fetched_urls (only URLs we confirmed exist)
    stale_count, stale_index_deleted = cleanup_stale_blobs(config.domain, fetched_urls, crawl_was_capped)
    result.pages_deleted_stale = stale_count
    result.index_documents_deleted += stale_index_deleted

    logger.info(
        "Domain crawl completed",
        extra={
            "domain": config.domain,
            "run_id": run_id,
            "pages_discovered": result.pages_discovered,
            "urls_enqueued": result.urls_enqueued,
            "pages_skipped_error": result.pages_skipped_error,
            "pages_deleted_stale": result.pages_deleted_stale,
            "index_documents_deleted": result.index_documents_deleted,
            "urls_skipped_non_html": result.urls_skipped_non_html,
            "urls_filtered_depth": result.urls_filtered_depth,
            "discovery_timed_out": result.discovery_timed_out,
            "crawl_was_capped": crawl_was_capped,
        },
    )

    # --- Pipeline logging: log_run_completed (FR-003) ---
    if run_id:
        CosmosLogService.log_run_completed(run_id, {
            "completed_at": datetime.now(timezone.utc).isoformat(),
            "status": "completed",
            "trigger_type": trigger_type,
            "schedule_expression": schedule_expression,
            "urls_discovered": result.pages_discovered,
            "urls_enqueued": result.urls_enqueued,
            "urls_skipped_non_html": result.urls_skipped_non_html,
            "urls_filtered_depth": result.urls_filtered_depth,
            "urls_skipped_out_of_scope": result.urls_skipped_out_of_scope,
            "pages_deleted_stale": result.pages_deleted_stale,
            "index_documents_deleted": result.index_documents_deleted,
            "discovery_timed_out": result.discovery_timed_out,
            "crawl_was_capped": crawl_was_capped,
            "discovered_urls": list(fetched_urls),
        })

    return result


def cleanup_stale_blobs(
    seed_domain: str,
    discovered_urls: set[str],
    crawl_was_capped: bool,
) -> tuple[int, int]:
    """Delete search index entries and markdown blobs for pages no longer discovered.

    For each stale blob, index entries are deleted first (safe crash-recovery
    order), then the blob itself.  When *crawl_was_capped* is ``True``, cleanup
    is skipped entirely because the discovered set is incomplete.

    Returns ``(blobs_deleted, index_documents_deleted)``.
    """
    if crawl_was_capped:
        logger.info(
            "Stale cleanup skipped -- crawl was capped or timed out",
            extra={"domain": seed_domain},
        )
        return 0, 0

    # Build the set of blob names for discovered URLs
    discovered_blob_names: set[str] = set()
    for url in discovered_urls:
        discovered_blob_names.add(url_to_blob_name(url))

    # List existing blobs for this domain
    prefix = seed_domain.replace(".", "-")
    existing_blobs = list_blobs_by_prefix(prefix)

    deleted = 0
    total_index_deleted = 0
    for blob_name in existing_blobs:
        if blob_name not in discovered_blob_names:
            source_url = ""
            try:
                metadata = read_blob_metadata(blob_name)
                source_url = metadata.get("source_url", "")
            except ResourceNotFoundError:
                logger.info(
                    "Stale blob already deleted by another process",
                    extra={"blob_name": blob_name, "domain": seed_domain},
                )
                continue
            except AzureError as exc:
                logger.error(
                    "Failed to read blob metadata for stale cleanup",
                    extra={"blob_name": blob_name, "domain": seed_domain, "error": str(exc)},
                )

            if source_url:
                idx_deleted, idx_failed = purge_url_data(source_url, blob_name)
                total_index_deleted += idx_deleted
                if idx_failed > 0:
                    logger.warning(
                        "Stale index deletion partially failed",
                        extra={"blob_name": blob_name, "source_url": source_url, "failed_count": idx_failed},
                    )
            else:
                try:
                    delete_markdown_blob(blob_name)
                except AzureError as exc:
                    logger.error(
                        "Stale blob deletion failed",
                        extra={"blob_name": blob_name, "domain": seed_domain, "error": str(exc)},
                    )

            deleted += 1
            logger.info(
                "Stale blob deleted",
                extra={"blob_name": blob_name, "domain": seed_domain},
            )

    logger.info(
        "Stale cleanup completed",
        extra={"domain": seed_domain, "blobs_deleted": deleted, "index_documents_deleted": total_index_deleted},
    )
    return deleted, total_index_deleted


def run_crawl(configs: list[CrawlConfig], invocation_id: str = "", trace_parent: str = "", trigger_type: str = "manual", schedule_expression: str = "") -> dict:
    """Execute crawl for all configured domains and return aggregated results."""
    started_at = datetime.now(timezone.utc)
    results: list[dict] = []
    run_ids: list[str] = []

    for config in configs:
        run_id = str(uuid.uuid4())
        run_ids.append(run_id)
        domain_result = crawl_domain(config, run_id=run_id, invocation_id=invocation_id, trace_parent=trace_parent, trigger_type=trigger_type, schedule_expression=schedule_expression)
        results.append(domain_result.model_dump())

    completed_at = datetime.now(timezone.utc)

    return {
        "status": "completed",
        "started_at": started_at.isoformat(),
        "completed_at": completed_at.isoformat(),
        "run_ids": run_ids,
        "results": results,
    }
