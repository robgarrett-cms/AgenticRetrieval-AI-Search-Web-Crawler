# Research: URL-to-Markdown Parser

**Feature**: 001-url-markdown-parser  
**Date**: 2026-03-18

## 1. HTML-to-Markdown Conversion Library

**Decision**: Use `markdownify` with `beautifulsoup4`

**Rationale**: `markdownify` wraps BeautifulSoup and provides a single-call `md()` function that converts HTML to markdown, preserving headings, lists, links, bold/italic, and code blocks. It is the most popular Python HTML→markdown library, actively maintained, and handles edge cases (nested elements, whitespace normalization) that a hand-rolled regex approach would miss. The C# reference code uses `HtmlAgilityPack` to parse HTML and extract text — `beautifulsoup4` is the Python equivalent for HTML parsing, and `markdownify` adds the conversion layer.

**Alternatives considered**:
- `html2text`: Older library, fewer configuration options, inconsistent handling of complex HTML structures
- Custom regex-based conversion: Fragile, hard to maintain, poor handling of nested/malformed HTML
- `trafilatura`: Focused on content extraction (boilerplate removal) rather than full HTML→markdown — could lose structural elements

## 2. HTTP Client for URL Fetching

**Decision**: Use `httpx` (synchronous mode)

**Rationale**: `httpx` provides configurable timeouts, automatic redirect following, custom User-Agent headers, and content size limits via streaming. The C# reference code uses `CrawlerX` (Abot2) with `IsHttpRequestAutoRedirectsEnabled = true` — `httpx` natively supports the same. It also aligns with modern Python HTTP best practices.

**Alternatives considered**:
- `requests`: No built-in timeout per-read, no streaming content size limit, no async option if needed later
- `aiohttp`: Async-only, adds complexity; not needed since Azure Functions V2 Python supports sync functions and the function processes URLs sequentially within a single invocation
- `urllib3` / `urllib.request`: Lower-level, requires manual redirect/timeout/header handling

## 3. Pydantic Models for Input/Output

**Decision**: Use Pydantic V2 models for all function input/output data structures

**Rationale**: User explicitly requires Pydantic models for input and output. Pydantic V2 provides validation, serialization, and type safety. Input model validates URL format; output model captures per-URL results (success/failure, output path, error reason). This mirrors the C# `ContentParserOutput` record pattern but adapted for Python.

**Alternatives considered**:
- Python dataclasses: No built-in validation, no `HttpUrl` type, would need manual validation code
- Plain dicts: No type safety, no validation, harder to test and document
- attrs: Less ecosystem support, no built-in URL validation

## 4. Output File Naming Convention

**Decision**: Use URL-derived sanitized file name (domain + path segments), falling back to SHA-256 hash prefix for very long or complex URLs

**Rationale**: The C# reference code derives file names from `Uri.Segments.Last()` (the last path segment of the URL), falling back to the full URL or a GUID. For our use case, a more readable approach is preferred: sanitize the domain + path into a valid blob name. For URLs that would produce names exceeding Azure Blob's 1024-char limit or containing special characters, use a truncated SHA-256 hash.

**Alternatives considered**:
- GUID-only: Not human-readable, impossible to correlate output to input URL without metadata
- Full URL encoding: Can produce very long blob names (Azure limit: 1024 chars)
- MD5 hash: SHA-256 is preferred for collision resistance, though either would work at this scale

## 5. VS Code Debugging Configuration

**Decision**: Provide `.vscode/launch.json`, `tasks.json`, and `settings.json` for F5 debugging with Azure Functions Core Tools

**Rationale**: User explicitly requires VS Code debuggability. Azure Functions Python V2 supports local debugging via `func host start` with the Python debugger attached. Standard `.vscode/` configuration files enable this out of the box.

**Alternatives considered**:
- No VS Code config (CLI-only debugging): Rejected per user requirement
- Docker-based debugging: Adds complexity, not needed for local development

## 6. Web Crawling Depth

**Decision**: Depth 0 — fetch only the specified URL, no link following

**Rationale**: The C# reference sets `MaxCrawlDepth` to 0 or 1 based on config and `MaxPagesToCrawl = 1`. Our spec is explicit: "fetch the web page at that URL." No requirement exists to follow links or crawl sub-pages. This keeps the implementation simple and predictable.

**Alternatives considered**:
- Depth 1 (follow links on page): Out of scope per spec, adds complexity and unpredictable execution time
- Full site crawl: Explicitly not requested, would require queue-based architecture

## 7. Content Extraction Strategy

**Decision**: Convert full HTML body to markdown (excluding scripts, styles, nav, footer)

**Rationale**: The C# reference uses `HtmlAgilityPack` to strip `<script>` tags and extract text from the document body, optionally filtering by a specific HTML tag ID. For our simpler use case, we strip `<script>`, `<style>`, `<nav>`, `<footer>`, and `<header>` tags, then convert the remaining body content to markdown. This preserves meaningful content while removing boilerplate.

**Alternatives considered**:
- Full page conversion (including nav/footer): Produces noisy markdown with navigation links, cookie banners, etc.
- Trafilatura content extraction: Would strip too aggressively, potentially losing desired structural content
- Tag-ID filtering (like C# `Website_Content_Tag_Id`): Too site-specific, won't generalize across arbitrary URLs
