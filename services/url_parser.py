import logging

from pydantic import HttpUrl, ValidationError

from models.input_models import SkippedLine, UrlEntry, UrlFileInput

logger = logging.getLogger(__name__)


def parse_url_file(content: str, blob_name: str) -> UrlFileInput:
    """Parse text file content line-by-line into validated URLs and skipped lines."""
    urls: list[UrlEntry] = []
    skipped_lines: list[SkippedLine] = []

    for line_number, raw_line in enumerate(content.splitlines(), start=1):
        line = raw_line.strip()

        if not line:
            continue

        try:
            validated_url = HttpUrl(line)
            if validated_url.scheme not in ("http", "https"):
                skipped_lines.append(
                    SkippedLine(
                        line_number=line_number,
                        content=line,
                        reason=f"Invalid URL scheme: {validated_url.scheme}",
                    )
                )
                continue
            urls.append(UrlEntry(url=validated_url, line_number=line_number))
        except ValidationError:
            skipped_lines.append(
                SkippedLine(
                    line_number=line_number,
                    content=line,
                    reason="Not a valid URL",
                )
            )

    for skipped in skipped_lines:
        logger.warning(
            "Line skipped",
            extra={
                "line_number": skipped.line_number,
                "content": skipped.content,
                "reason": skipped.reason,
            },
        )

    return UrlFileInput(
        source_blob_name=blob_name,
        urls=urls,
        skipped_lines=skipped_lines,
    )
