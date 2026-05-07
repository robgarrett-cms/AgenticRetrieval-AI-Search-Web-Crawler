"""Search Query Manager — orchestrates Agentic Retrieval queries."""

import logging
import os
import re
import threading

from azure.core.exceptions import HttpResponseError
from azure.identity import DefaultAzureCredential
from azure.search.documents.knowledgebases import KnowledgeBaseRetrievalClient
from azure.search.documents.knowledgebases.models import (
    KnowledgeBaseMessage,
    KnowledgeBaseMessageTextContent,
    KnowledgeBaseRetrievalRequest,
    SearchIndexKnowledgeSourceParams,
)
from tenacity import retry, retry_if_exception_type, stop_after_attempt, wait_exponential

from services.circuit_breaker import circuit_breaker

logger = logging.getLogger(__name__)

_credential = DefaultAzureCredential()

_cb = circuit_breaker("search-kb-retrieval", failure_threshold=5, cooldown_seconds=60)

# Pattern emitted by the Knowledge Base in `answer` text. Compiled once at
# module load — substitution is ~50 µs per response (no I/O, no extra LLM call).
_REF_ID_PATTERN = re.compile(r"\[ref_id:(\d+)\]")

# Cached KnowledgeBaseRetrievalClient (thread-safe, lazy init).
# The Azure SDK clients are thread-safe and intended to be reused across
# requests — see https://learn.microsoft.com/azure/azure-functions/manage-connections#static-clients.
# Reusing the client preserves the underlying HTTPS connection pool and
# bearer-token caching, eliminating per-request TLS handshake + token
# acquisition overhead on the hot /api/search path.
_kb_client: KnowledgeBaseRetrievalClient | None = None
_kb_client_lock = threading.Lock()


def _get_kb_client() -> KnowledgeBaseRetrievalClient:
    """Return a cached KnowledgeBaseRetrievalClient (double-checked locking)."""
    global _kb_client
    if _kb_client is None:
        with _kb_client_lock:
            if _kb_client is None:
                _kb_client = KnowledgeBaseRetrievalClient(
                    endpoint=os.environ["SEARCH_ENDPOINT"],
                    knowledge_base_name=os.environ["KNOWLEDGE_BASE_NAME"],
                    credential=_credential,
                )
    return _kb_client


def _is_transient_error(exc: BaseException) -> bool:
    """Return True for transient HTTP errors (429, 5xx) that should be retried."""
    if isinstance(exc, HttpResponseError):
        return exc.status_code == 429 or (exc.status_code is not None and exc.status_code >= 500)
    return False


@_cb
@retry(
    stop=stop_after_attempt(5),
    wait=wait_exponential(multiplier=1, min=2, max=60),
    retry=retry_if_exception_type(HttpResponseError),
    before_sleep=lambda rs: logger.warning("KB retrieval retrying (attempt %d): %s", rs.attempt_number, rs.outcome.exception()),
)
def _retrieve_with_retry(client: KnowledgeBaseRetrievalClient, req: KnowledgeBaseRetrievalRequest):
    """Execute the knowledge base retrieval with retry on transient errors."""
    return client.retrieve(retrieval_request=req)


def warm_kb_client() -> dict:
    """Warm the cached KnowledgeBaseRetrievalClient and return a status dict.

    Used by the /api/ping keep-alive endpoint to:
    - Force lazy-init of the singleton client (TLS handshake + token cache prime)
    - Keep the underlying HTTPS connection pool to *.search.windows.net warm

    Does NOT call retrieve() — that would consume LLM tokens. Returns whether
    the client was already initialized so callers can observe warm vs cold.
    """
    was_warm = _kb_client is not None
    client = _get_kb_client()
    return {
        "kb_client_initialized": True,
        "kb_client_was_warm": was_warm,
        "endpoint_host": getattr(client, "_endpoint", os.environ.get("SEARCH_ENDPOINT", "")),
    }


def query_knowledge_base(question: str) -> dict:
    """Query the knowledge base via Agentic Retrieval.

    Returns a dict with keys: answer, references, activity.
    """
    knowledge_source_name = os.environ["KNOWLEDGE_SOURCE_NAME"]

    # Reranker threshold acts as a quality floor (functional equivalent of
    # 'top N' for this Knowledge Base API — raising it returns fewer, higher-
    # quality references). Score is on a 0.0–4.0 scale where:
    #   4.0 = highly relevant, 3.0 = relevant, 2.0 = somewhat relevant,
    #   1.0 = barely related, 0.0 = irrelevant.
    # Default 1.5 drops 'irrelevant' + 'barely related' results while keeping
    # the broader middle tier (avoids empty result sets on niche queries).
    # Configurable via KB_RERANKER_THRESHOLD env var. Set to 0 to disable.
    try:
        reranker_threshold = float(os.environ.get("KB_RERANKER_THRESHOLD", "1.5"))
    except ValueError:
        reranker_threshold = 1.5

    client = _get_kb_client()

    source_params = SearchIndexKnowledgeSourceParams(
        knowledge_source_name=knowledge_source_name,
        include_references=True,
        include_reference_source_data=True,
        always_query_source=True,
    )
    if reranker_threshold > 0:
        source_params.reranker_threshold = reranker_threshold

    req = KnowledgeBaseRetrievalRequest(
        messages=[
            KnowledgeBaseMessage(
                role="user",
                content=[KnowledgeBaseMessageTextContent(text=question)],
            )
        ],
        knowledge_source_params=[source_params],
        include_activity=True,
    )

    result = _retrieve_with_retry(client, req)

    # Extract answer text
    answer_parts = []
    for resp in result.response:
        for content in resp.content:
            answer_parts.append(content.text)
    answer = "\n\n".join(answer_parts) if answer_parts else "No answer found."

    # Extract references
    references = [ref.as_dict() for ref in result.references] if result.references else []

    # Extract activity
    activity = [act.as_dict() for act in result.activity] if result.activity else []

    # Build a citation-formatted answer (deterministic regex post-processing — no
    # extra LLM call, ~50 µs per response). Replaces [ref_id:N] markers with
    # 1-indexed [k] citations and appends a "### Related Links (k)" section.
    formatted_answer, citations = _format_answer_with_citations(answer, references)

    logger.info(
        "Knowledge base query complete",
        extra={
            "question_length": len(question),
            "has_answer": bool(answer_parts),
            "citation_count": len(citations),
        },
    )

    return {
        "answer": answer,                  # original KB output (with [ref_id:N] markers) — kept for back-compat
        "formatted_answer": formatted_answer,  # markdown-ready, [k] markers + Related Links
        "citations": citations,            # ordered list of {index, url} for clients that prefer structured data
        "references": references,
        "activity": activity,
    }


def _format_answer_with_citations(answer: str, references: list[dict]) -> tuple[str, list[dict]]:
    """Replace ``[ref_id:N]`` markers in *answer* with 1-indexed ``[k]`` citations
    and append a ``### Related Links (k)`` markdown section.

    Pure string transformation — no I/O, no LLM call. Idempotent: duplicate
    ``[ref_id:N]`` markers map to the same ``[k]`` (URL-deduplicated).

    Returns ``(formatted_answer, citations)`` where ``citations`` is a list
    of ``{"index": int, "url": str}`` in citation order.

    If *answer* contains no ``[ref_id:N]`` markers, returns the answer unchanged
    and an empty citations list (no Related Links section appended).
    """
    if not answer or not references:
        return answer, []

    # Build O(1) ref_id -> source_url lookup. KB IDs are stringified ints.
    ref_url_by_id: dict[str, str] = {}
    for ref in references:
        ref_id = ref.get("id")
        if ref_id is None:
            continue
        source_data = ref.get("source_data") or {}
        url = source_data.get("source_url") or ""
        if url:
            ref_url_by_id[str(ref_id)] = url

    if not ref_url_by_id:
        return answer, []

    # Map each unique URL to a 1-indexed citation number, in order of first
    # appearance in the answer text. Identical URLs collapse to the same number.
    url_to_citation: dict[str, int] = {}
    citations: list[dict] = []

    def _replace(match: re.Match) -> str:
        ref_id = match.group(1)
        url = ref_url_by_id.get(ref_id)
        if not url:
            # Unknown ref_id — leave the original marker intact rather than dropping context.
            return match.group(0)
        idx = url_to_citation.get(url)
        if idx is None:
            idx = len(url_to_citation) + 1
            url_to_citation[url] = idx
            citations.append({"index": idx, "url": url})
        return f"[{idx}]"

    rewritten = _REF_ID_PATTERN.sub(_replace, answer)

    if not citations:
        return _ensure_paragraph_breaks(rewritten), []

    # Normalize paragraph breaks in the answer body before appending the
    # Related Links section — LLMs sometimes emit a single "\n" between
    # paragraphs despite instructions, which renders as a soft break (or a
    # wall of text) in some markdown clients. Promote prose-line breaks to
    # blank lines so paragraphs render correctly everywhere.
    body = _ensure_paragraph_breaks(rewritten)

    # Append the Related Links section. Each link is its own paragraph
    # (separated by a blank line) so renderers that treat "\n" as a soft
    # break still display them on separate lines with breathing room.
    link_lines = [f"Link {c['index']}: {c['url']}" for c in citations]
    formatted = (
        body
        + "\n\n---\n\n"
        + f"### Related Links ({len(citations)})\n\n"
        + "\n\n".join(link_lines)
    )
    return formatted, citations


# Lines that already act as their own block in markdown — we must NOT insert
# a blank line *between* a list/heading/table/blockquote/code line and an
# adjacent line of the same kind, because that would break the block.
_BLOCK_LINE_PATTERN = re.compile(
    r"^\s*(?:[-*+]\s|\d+[.)]\s|#{1,6}\s|>\s?|\||```|~~~)"
)


def _ensure_paragraph_breaks(text: str) -> str:
    """Promote single ``\\n`` line breaks between prose lines to ``\\n\\n``.

    Many markdown renderers (and the Web Chat ``markdown-it`` config used by
    the bundled widget, with ``breaks: true``) render a lone ``\\n`` as a
    soft line break rather than a paragraph boundary. The KB LLM occasionally
    emits prose with single newlines, producing a wall-of-text appearance.

    This pass walks the text line-by-line and, between two consecutive
    non-empty *prose* lines, inserts a blank line. Lines that begin a
    markdown block (lists, headings, tables, blockquotes, fenced code) are
    left untouched so their structure is preserved.

    Pure string transformation. Idempotent — running it twice yields the
    same result as running it once.
    """
    if not text:
        return text

    # Normalize Windows/Mac line endings so the splitter is consistent.
    normalized = text.replace("\r\n", "\n").replace("\r", "\n")
    lines = normalized.split("\n")

    out: list[str] = []
    in_fence = False
    for i, line in enumerate(lines):
        out.append(line)

        # Track fenced code blocks so we never inject blank lines inside one.
        stripped = line.lstrip()
        if stripped.startswith("```") or stripped.startswith("~~~"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue

        if i == len(lines) - 1:
            continue
        nxt = lines[i + 1]

        # Only act when both the current and next lines are non-empty prose.
        if not line.strip() or not nxt.strip():
            continue
        if _BLOCK_LINE_PATTERN.match(line) or _BLOCK_LINE_PATTERN.match(nxt):
            continue

        # Two adjacent prose lines with only a single newline between them —
        # insert a blank line to force a paragraph break.
        out.append("")

    return "\n".join(out)
