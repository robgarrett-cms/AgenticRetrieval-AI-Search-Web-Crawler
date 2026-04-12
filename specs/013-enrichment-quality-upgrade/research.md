# Research: Enrichment & Retrieval Quality Upgrade

**Feature**: 013-enrichment-quality-upgrade
**Date**: 2026-04-11

## Research Task 1: Proposition-Based Summarization for Search

**Question**: How to generate proposition-based summaries that maximize search retrieval quality?

**Decision**: Use a two-part summary: narrative overview (10-20 sentences for semantic similarity) concatenated with atomic propositions (20-40 self-contained facts for keyword/BM25 matching). Concatenated with "\n\nKey Facts:\n" separator.

**Rationale**: Narrative text produces strong embedding vectors for semantic search. Atomic propositions add keyword density for lexical (BM25) matching. The combination covers both search strategies. Research on proposition-based retrieval (Chen et al., "Dense X Retrieval") shows 15-30% improvement in retrieval accuracy when facts are decomposed into atomic statements.

**Alternatives considered**:
- Propositions only (no narrative) -- poor embedding quality for thematic queries
- Narrative only (current approach) -- loses specific facts in generalization
- Separate fields for narrative and propositions -- more schema complexity, marginal benefit over concatenation

## Research Task 2: GPT Output Token Budget for Extended Enrichment

**Question**: Can GPT-4.1 reliably produce narrative + propositions + entities + keywords in a single call?

**Decision**: Yes. GPT-4.1 supports 16K output tokens. The combined output (20 narrative sentences + 40 propositions + ~50 entity values + 30 keywords) is approximately 2000-3000 tokens -- well within limits.

**Rationale**: A single GPT call is more efficient than multiple calls (lower latency, lower cost). The structured JSON output format constrains the response. Temperature 0.0 ensures deterministic, factual extraction.

**Alternatives considered**:
- Two separate GPT calls (one for summary+propositions, one for entities) -- doubles latency and cost
- Using a smaller model for entity extraction -- inconsistent quality, added complexity

## Research Task 3: Azure AI Search Collection(Edm.String) Field Behavior

**Question**: How do Collection(Edm.String) fields behave for search and filter operations?

**Decision**: Collection(Edm.String) fields support both `filterable` (OData `any()` lambda) and `searchable` (full-text search across all values). This is ideal for entity fields like `entities_programs` and `entities_dates`.

**Rationale**: Azure AI Search treats each string in the collection as a separate token for full-text search. For filtering, OData `any()` lambda enables exact match (e.g., `entities_programs/any(p: p eq 'DMEPOS moratorium')`). Both operations are indexed and performant.

## Research Task 4: Scoring Profile Weight Impact

**Question**: What is the actual impact of changing scoring weights from `summary: 5, page_chunk: 2` to `page_chunk: 5, summary: 3`?

**Decision**: The new weights make chunk-level text matches 1.67x more influential than summary matches (5/3). This reverses the current 2.5x summary bias (5/2). Combined with the semantic config reorder (page_chunk first), this ensures detail-oriented queries surface the right chunks.

**Rationale**: The scoring profile is a text-weight boost applied during BM25 scoring. It multiplies the TF-IDF score of each field by its weight. Rebalancing to chunk-first means a query term appearing in a chunk gets 5x boost vs. 3x for the same term in the summary.

## Research Task 5: Knowledge Base Answer Instructions Effectiveness

**Question**: How reliably do Azure AI Search Knowledge Base answer instructions constrain GPT behavior?

**Decision**: Answer instructions are passed as system-level context to the GPT model during answer synthesis. They are effective for: (1) tone control, (2) citation behavior, (3) scope restriction, (4) refusal patterns. They are NOT a security boundary -- determined prompt injection attacks can sometimes bypass them. Defense-in-depth (input validation + output filtering) is recommended for production.

**Rationale**: The answer instructions are the primary mechanism for controlling Knowledge Base output behavior. Our instructions include explicit refusal patterns for out-of-scope queries and prompt injection. This is sufficient for the current use case (internal knowledge base for CMS content).

## Research Task 6: Graceful Handling of Missing Enrichment Fields

**Question**: How to handle GPT responses that omit propositions or entities?

**Decision**: Use `.get()` with empty defaults for all new fields. If `propositions` is missing, use empty list. If `entities` is missing, use empty dict with empty list values for each key. The enrichment proceeds with whatever fields are present.

**Rationale**: GPT occasionally omits fields from JSON output, especially under rate limiting or when content is very short. Defensive parsing ensures the pipeline never fails due to a missing optional field. The summary and keywords fields (which existed before) remain mandatory with fallback to content[:500].
