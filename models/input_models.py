from pydantic import BaseModel, HttpUrl, field_validator


class UrlEntry(BaseModel):
    """Represents a single URL parsed from an input text file."""

    url: HttpUrl
    line_number: int

    @field_validator("line_number")
    @classmethod
    def line_number_must_be_positive(cls, v: int) -> int:
        if v < 1:
            raise ValueError("line_number must be >= 1")
        return v


class SkippedLine(BaseModel):
    """Represents a line from the input file that could not be parsed as a valid URL."""

    line_number: int
    content: str
    reason: str

    @field_validator("content")
    @classmethod
    def truncate_content(cls, v: str) -> str:
        return v[:200]


class UrlFileInput(BaseModel):
    """Represents the parsed content of an input text file containing URLs."""

    source_blob_name: str
    urls: list[UrlEntry] = []
    skipped_lines: list[SkippedLine] = []
