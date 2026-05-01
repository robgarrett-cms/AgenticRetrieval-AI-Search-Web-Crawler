import logging
import os
import re

import tiktoken

from models.search_models import MarkdownChunk

logger = logging.getLogger(__name__)

_HEADING_PATTERN = re.compile(r"^(#{1,3})\s+", re.MULTILINE)

# Cache tiktoken encoder at module load — encoder construction does a small
# amount of work and we use it on every chunk_markdown call.
_ENCODING = tiktoken.get_encoding("cl100k_base")


def _count_tokens(text: str, encoding: tiktoken.Encoding) -> int:
    return len(encoding.encode(text))


def chunk_markdown(
    content: str, source_url: str, source_file_name: str
) -> list[MarkdownChunk]:
    """Split markdown by headings, with fallback to token-window chunking."""
    max_tokens = int(os.environ.get("CHUNK_MAX_TOKENS", "512"))
    overlap_tokens = int(os.environ.get("CHUNK_OVERLAP_TOKENS", "50"))
    encoding = _ENCODING

    # Split by headings (H1/H2/H3)
    sections = _split_by_headings(content)

    chunks: list[MarkdownChunk] = []
    chunk_index = 0

    for section in sections:
        section = section.strip()
        if not section:
            continue

        token_count = _count_tokens(section, encoding)

        if token_count <= max_tokens:
            chunks.append(
                MarkdownChunk(
                    chunk_text=section,
                    chunk_index=chunk_index,
                    source_url=source_url,
                    source_file_name=source_file_name,
                    token_count=token_count,
                )
            )
            chunk_index += 1
        else:
            # Section exceeds max tokens — use sliding window
            sub_chunks = _sliding_window_chunk(
                section, max_tokens, overlap_tokens, encoding
            )
            for sub_text in sub_chunks:
                tc = _count_tokens(sub_text, encoding)
                chunks.append(
                    MarkdownChunk(
                        chunk_text=sub_text,
                        chunk_index=chunk_index,
                        source_url=source_url,
                        source_file_name=source_file_name,
                        token_count=tc,
                    )
                )
                chunk_index += 1

    total_tokens = sum(c.token_count for c in chunks)
    logger.info(
        "Markdown chunked",
        extra={
            "source_file_name": source_file_name,
            "chunk_count": len(chunks),
            "total_tokens": total_tokens,
        },
    )
    return chunks


def _split_by_headings(content: str) -> list[str]:
    """Split markdown content by H1/H2/H3 headings."""
    positions = [m.start() for m in _HEADING_PATTERN.finditer(content)]

    if not positions:
        return [content] if content.strip() else []

    sections: list[str] = []
    # Content before first heading
    if positions[0] > 0:
        preamble = content[: positions[0]].strip()
        if preamble:
            sections.append(preamble)

    for i, pos in enumerate(positions):
        end = positions[i + 1] if i + 1 < len(positions) else len(content)
        sections.append(content[pos:end])

    return sections


def _sliding_window_chunk(
    text: str,
    max_tokens: int,
    overlap_tokens: int,
    encoding: tiktoken.Encoding,
) -> list[str]:
    """Chunk text by sliding token window."""
    tokens = encoding.encode(text)
    chunks: list[str] = []
    start = 0

    while start < len(tokens):
        end = min(start + max_tokens, len(tokens))
        chunk_tokens = tokens[start:end]
        chunks.append(encoding.decode(chunk_tokens))

        if end >= len(tokens):
            break
        start += max_tokens - overlap_tokens

    return chunks
