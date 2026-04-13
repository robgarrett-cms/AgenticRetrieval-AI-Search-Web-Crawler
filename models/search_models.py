from pydantic import BaseModel, Field, field_validator


class QueryRequest(BaseModel):
    """Request body for the SearchQuery HTTP endpoint."""

    question: str

    @field_validator("question")
    @classmethod
    def question_must_not_be_empty(cls, v: str) -> str:
        stripped = v.strip()
        if not stripped:
            raise ValueError("The 'question' field cannot be empty.")
        return stripped


class MarkdownChunk(BaseModel):
    """A single chunk of markdown content ready for embedding and indexing."""

    chunk_text: str
    chunk_index: int
    source_url: str
    source_file_name: str
    token_count: int


class SearchDocument(BaseModel):
    """A document as pushed to the Azure AI Search index."""

    id: str
    page_chunk: str
    page_embedding: list[float]
    summary: str
    summary_embedding: list[float]
    keywords: list[str]
    source_url: str
    source_file_name: str
    chunk_index: int


class DocumentEnrichment(BaseModel):
    """Document-level enrichments generated before chunking."""

    summary: str
    keywords: list[str]
    summary_embedding: list[float]
    propositions: list[str] = []
    entities_organizations: list[str] = []
    entities_programs: list[str] = []
    entities_dates: list[str] = []
    entities_locations: list[str] = []
    entities_regulations: list[str] = []


class IndexingResult(BaseModel):
    """Top-level result for a single function invocation."""

    source_file_name: str
    total_chunks: int
    indexed_count: int
    failed_count: int
    processing_time_seconds: float
    step_logs: dict = Field(default_factory=dict)
