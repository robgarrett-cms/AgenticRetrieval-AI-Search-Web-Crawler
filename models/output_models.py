from pydantic import BaseModel, HttpUrl

from models.input_models import SkippedLine


class MarkdownResult(BaseModel):
    """Represents the result of converting a single URL's content to markdown."""

    source_url: HttpUrl
    output_blob_name: str
    content_length: int
    title: str | None = None


class ProcessingError(BaseModel):
    """Represents a failure to process a single URL."""

    source_url: HttpUrl
    error_type: str
    error_message: str
    http_status_code: int | None = None


class ProcessingResult(BaseModel):
    """Top-level result for the entire function invocation."""

    source_blob_name: str
    total_urls: int
    successful: list[MarkdownResult] = []
    failed: list[ProcessingError] = []
    skipped_lines: list[SkippedLine] = []
    processing_time_seconds: float
