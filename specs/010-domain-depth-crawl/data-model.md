# Data Model: Domain-Depth Crawl with Content Change Detection

**Feature**: 010-domain-depth-crawl  
**Date**: 2026-04-06

## Entities

### CrawlConfig

Configuration for a single domain crawl, parsed from application settings.

| Field | Type | Description | Validation |
|-------|------|-------------|------------|
| seed_url | string (HTTPS URL) | Full URL of the seed page (e.g., `https://abc.gov`) | Must be valid HTTP/HTTPS URL |
| domain | string | Extracted netloc from seed_url (e.g., `abc.gov`) | Auto-derived, lowercase |
| max_depth | int | Maximum depth to crawl from seed page | >= 0 |
| delay_seconds | float | Seconds to wait between requests to this domain | >= 0.0 |
| max_urls | int | Maximum number of URLs to process for this domain | >= 1, default 100 |

**Source**: Parsed from `CRAWL_DOMAINS` (JSON string) and `CRAWL_MAX_DEPTH`, `CRAWL_DELAY_SECONDS`, `CRAWL_MAX_URLS` environment variables.

### CrawlJob

Represents a single crawl execution triggered via HTTP.

| Field | Type | Description |
|-------|------|-------------|
| configs | list[CrawlConfig] | One config per seed domain to crawl |
| started_at | datetime | Timestamp when crawl began |
| results | list[DomainCrawlResult] | One result per domain after crawl completes |

**State transitions**: Created → Running → Completed

### DomainCrawlResult

Outcome of crawling a single seed domain.

| Field | Type | Description |
|-------|------|-------------|
| domain | string | The domain that was crawled |
| seed_url | string | The seed URL |
| pages_discovered | int | Total in-scope URLs found |
| pages_processed | int | URLs that were fetched and stored (new or changed) |
| pages_skipped_unchanged | int | URLs skipped due to matching content hash |
| pages_skipped_error | int | URLs that failed to fetch |
| pages_deleted_stale | int | Previously stored blobs deleted (no longer discovered) |
| urls_skipped_out_of_scope | int | URLs rejected (wrong domain or exceeds depth) |

### DiscoveredUrl

A URL found during link discovery on a fetched page.

| Field | Type | Description | Validation |
|-------|------|-------------|------------|
| url | string | Normalized absolute URL | Must be HTTP/HTTPS, same domain as seed |
| depth | int | Depth relative to seed page (seed = 0) | >= 0 |
| parent_url | string | URL of the page where this link was found | Valid URL |

### ContentHashRecord

Content hash stored as blob metadata for change detection.

| Field | Type | Description |
|-------|------|-------------|
| content_hash | string | SHA-256 hex digest of the markdown output | 64-char hex string |
| source_url | string | Original URL that produced this content | Already stored as existing `source_url` metadata |

**Storage**: Both fields stored as Azure Blob metadata on the markdown output blob.

## Relationships

```
CrawlConfig (1) ──triggers──> DomainCrawlResult (1)
CrawlConfig (1) ──scopes──> DiscoveredUrl (many)
DiscoveredUrl (1) ──produces──> ContentHashRecord (0..1)
  - 0 if content unchanged (skipped) or fetch failed
  - 1 if new or changed content was stored
```

## Entities Removed (Legacy)

The following entities from `models/input_models.py` are deleted as part of FR-015:

- **UrlEntry**: Represented a single URL from a text file input. No longer needed.
- **SkippedLine**: Represented a line that couldn't be parsed. No longer needed.
- **UrlFileInput**: Represented a parsed text file. No longer needed.

## Settings Model

New application settings (added to `local.settings.sample.json`):

| Setting | Type | Default | Description |
|---------|------|---------|-------------|
| `CRAWL_DOMAINS` | JSON string | (required) | JSON array of seed domain URLs, e.g., `["https://abc.gov", "https://sub.abc.gov/docs"]` |
| `CRAWL_MAX_DEPTH` | int | `2` | Default maximum crawl depth for all domains |
| `CRAWL_DELAY_SECONDS` | float | `1.0` | Seconds to wait between requests to a domain |
| `CRAWL_MAX_URLS` | int | `100` | Maximum number of URLs to process per domain per crawl run |
