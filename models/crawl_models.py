from urllib.parse import urlparse

from pydantic import BaseModel, field_validator


class CrawlConfig(BaseModel):
    """Configuration for a single domain crawl."""

    seed_url: str
    domain: str = ""
    path_prefix: str = ""
    max_depth: int = 2
    max_urls: int = 300

    @field_validator("max_depth")
    @classmethod
    def depth_non_negative(cls, v: int) -> int:
        if v < 0:
            raise ValueError("max_depth must be >= 0")
        return v

    @field_validator("max_urls")
    @classmethod
    def max_urls_positive(cls, v: int) -> int:
        if v < 1:
            raise ValueError("max_urls must be >= 1")
        return v

    def model_post_init(self, __context: object) -> None:
        parsed = urlparse(self.seed_url)
        self.domain = (parsed.netloc or "").lower()
        self.path_prefix = parsed.path.rstrip("/") if parsed.path and parsed.path != "/" else ""


class DomainCrawlResult(BaseModel):
    """Outcome of crawling a single seed domain."""

    domain: str = ""
    seed_url: str = ""
    pages_discovered: int = 0
    pages_processed: int = 0
    pages_skipped_unchanged: int = 0
    pages_skipped_error: int = 0
    pages_deleted_stale: int = 0
    index_documents_deleted: int = 0
    urls_enqueued: int = 0
    urls_skipped_non_html: int = 0
    urls_filtered_depth: int = 0
    urls_skipped_out_of_scope: int = 0
    discovery_timed_out: bool = False


class UrlQueueMessage(BaseModel):
    """Queue message payload for a single URL to process."""

    url: str
    domain: str
    run_id: str = ""
