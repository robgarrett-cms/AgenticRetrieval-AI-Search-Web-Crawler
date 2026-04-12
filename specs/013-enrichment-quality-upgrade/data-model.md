# Data Model: Enrichment & Retrieval Quality Upgrade

**Feature**: 013-enrichment-quality-upgrade
**Date**: 2026-04-11

## Modified Entities

### DocumentEnrichment (models/search_models.py)

Add proposition and entity fields to the existing model.

| Field (new) | Type | Default | Purpose |
|-------------|------|---------|---------|
| `propositions` | list[str] | [] | Atomic self-contained factual statements decomposed from document |
| `entities_organizations` | list[str] | [] | Organization and agency names (e.g., "CMS", "HHS OIG") |
| `entities_programs` | list[str] | [] | Program, policy, initiative, regulation names (e.g., "DMEPOS moratorium") |
| `entities_dates` | list[str] | [] | Dates in YYYY-MM-DD format (e.g., "2026-02-25") |
| `entities_locations` | list[str] | [] | Geographic locations (e.g., "Nevada", "San Francisco") |
| `entities_regulations` | list[str] | [] | Regulatory references (e.g., "Federal Register 2026-03971") |

Existing fields unchanged: `summary`, `keywords`, `summary_embedding`.

**Note**: The `summary` field value changes from a short narrative to a concatenated narrative + propositions string: `narrative + "\n\nKey Facts:\n" + "\n".join(propositions)`. The field type (str) and index schema remain the same.

## New Search Index Fields (services/search_setup.py)

6 new fields added to the index schema, attached to every chunk (denormalized).

| Field | Type | Filterable | Searchable | Sortable | Purpose |
|-------|------|-----------|-----------|---------|---------|
| `entities_organizations` | Collection(Edm.String) | Yes | Yes | No | Filter/search by organization |
| `entities_programs` | Collection(Edm.String) | Yes | Yes | No | Filter/search by program name |
| `entities_dates` | Collection(Edm.String) | Yes | No | No | Filter by date |
| `entities_locations` | Collection(Edm.String) | Yes | Yes | No | Filter/search by location |
| `entities_regulations` | Collection(Edm.String) | Yes | Yes | No | Filter/search by regulation ref |
| `relationships` | Collection(Edm.String) | No | Yes | No | Searchable atomic propositions |

## Modified Configurations

### Semantic Configuration (services/search_setup.py)

**Before**:
- content_fields: `summary` (1st), `page_chunk` (2nd)
- keywords_fields: `keywords`

**After**:
- content_fields: `page_chunk` (1st), `summary` (2nd)
- keywords_fields: `keywords`, `entities_programs`

### Scoring Profile (services/search_setup.py)

**Before**: `summary: 5, page_chunk: 2`
**After**: `page_chunk: 5, summary: 3`

### Knowledge Source Search Fields (services/search_setup.py)

**Before**: `summary`, `page_chunk`, `keywords`
**After**: `summary`, `page_chunk`, `keywords`, `entities_programs`, `relationships`

### Knowledge Base Answer Instructions (services/search_setup.py)

Updated to use `KNOWLEDGE_BASE_ANSWER_INSTRUCTIONS` from `prompts/knowledge_base.py` with facts-only, polite decline, and prompt injection protection.

## Enrichment Service Flow (services/enrichment_service.py)

**Before**: GPT returns `{summary, keywords}` -> generate summary_embedding -> return DocumentEnrichment

**After**:
1. GPT returns `{summary, propositions, entities, keywords}`
2. Parse with defaults: `propositions = parsed.get("propositions", [])`, entities with empty dict/list fallback
3. Concatenate: `combined_summary = summary + "\n\nKey Facts:\n" + "\n".join(propositions)`
4. Generate summary_embedding from `combined_summary`
5. Return DocumentEnrichment with all fields populated

## Indexing Pipeline Flow (managers/search_indexing_manager.py)

Each chunk document now includes 6 new fields from the enrichment:

```python
{
    "id": doc_id,
    "page_chunk": chunk.chunk_text,
    "page_embedding": embedding,
    "summary": enrichment.summary,              # Now: narrative + propositions
    "summary_embedding": enrichment.summary_embedding,
    "keywords": enrichment.keywords,            # Now: 15-30 keywords
    "source_url": chunk.source_url,
    "source_file_name": chunk.source_file_name,
    "chunk_index": chunk.chunk_index,
    # NEW fields:
    "entities_organizations": enrichment.entities_organizations,
    "entities_programs": enrichment.entities_programs,
    "entities_dates": enrichment.entities_dates,
    "entities_locations": enrichment.entities_locations,
    "entities_regulations": enrichment.entities_regulations,
    "relationships": enrichment.propositions,   # Atomic facts for structured search
}
```
