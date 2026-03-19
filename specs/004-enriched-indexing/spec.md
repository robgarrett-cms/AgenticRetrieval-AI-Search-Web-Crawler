# Feature Specification: Enriched Indexing

**Feature Branch**: `004-enriched-indexing`  
**Created**: 2026-03-18  
**Status**: Draft  
**Input**: User description: "Enhance search indexing with document summaries, keyword extraction, summary vectors, semantic config updates, and scoring profiles."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Enrich Chunks with Document Summary and Keywords (Priority: P1)

When a markdown file is indexed, the system generates a summary of the entire document and extracts keywords/keyphrases. These enrichments are associated with every chunk and stored as additional fields in the search index. The summary is also vectorized with its own embedding field.

**Why this priority**: Summary and keyword enrichment dramatically improve retrieval quality by providing document-level context to each chunk.

**Independent Test**: Index a markdown file → query the search index → verify each chunk document has `summary`, `summary_embedding`, and `keywords` fields populated.

**Acceptance Scenarios**:

1. **Given** a markdown file is processed by the indexing function, **When** chunks are pushed to the index, **Then** each chunk includes a `summary` field containing a concise summary of the full document.
2. **Given** a markdown file is processed, **When** chunks are pushed to the index, **Then** each chunk includes a `keywords` field with extracted keyphrases.
3. **Given** a markdown file is processed, **When** chunks are pushed to the index, **Then** each chunk includes a `summary_embedding` vector field for the summary.

---

### User Story 2 - Update Index Schema with Semantic Config and Scoring Profile (Priority: P1)

The search index schema is updated to include the new fields (summary, summary_embedding, keywords), the semantic configuration is updated to prioritize summary before page_chunk as content fields and include keywords as keyword fields, and a scoring profile weights summary highest and chunk next.

**Why this priority**: Without the schema update, the enrichments can't be stored or used in search.

**Acceptance Scenarios**:

1. **Given** the index is created, **When** checking the schema, **Then** it includes `summary` (Edm.String), `summary_embedding` (Collection(Edm.Single)), and `keywords` (Collection(Edm.String)) fields.
2. **Given** the semantic config, **When** examining it, **Then** `summary` is the first content field and `page_chunk` is the second, and `keywords` is a keyword field.
3. **Given** the scoring profile, **When** a search query uses it, **Then** matches in `summary` are boosted higher than matches in `page_chunk`.

---

### Edge Cases

- What if the markdown content is too short to generate a meaningful summary?  
  → Use the full content as the summary.
- What if keyword extraction returns no keyphrases?  
  → Store an empty list for the keywords field.
- What if the summary exceeds the embedding model's token limit?  
  → Truncate the summary to fit within the token limit before embedding.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST generate a concise summary of the entire markdown document using Azure OpenAI (GPT model) before chunking.
- **FR-002**: System MUST extract keywords and keyphrases from the markdown document using Azure OpenAI.
- **FR-003**: System MUST generate a vector embedding for the document summary.
- **FR-004**: System MUST associate the summary text, summary embedding, and keywords with every chunk pushed to the index.
- **FR-005**: System MUST add `summary` (Edm.String), `summary_embedding` (Collection(Edm.Single) 3072-dim), and `keywords` (Collection(Edm.String)) fields to the index schema.
- **FR-006**: System MUST update the semantic configuration to list `summary` as the first content field before `page_chunk`, and `keywords` as keyword fields.
- **FR-007**: System MUST create a scoring profile named `boost_summary` with text weights: `summary` = 5, `page_chunk` = 2.
- **FR-008**: System MUST include `summary_embedding` in the vector search profile alongside the existing `page_embedding`.

### Key Entities

- **Document Summary**: A concise text summary of the entire markdown file, generated via LLM.
- **Keywords**: A list of keyphrases extracted from the markdown file.
- **Summary Embedding**: A 3072-dim vector embedding of the document summary.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Every indexed chunk contains non-empty `summary`, `summary_embedding`, and `keywords` fields.
- **SC-002**: Searches against the index return results where summary-matching documents score higher than chunk-only matches.
- **SC-003**: The semantic configuration lists `summary` before `page_chunk` in content fields.
