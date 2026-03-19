# Implementation Plan: Enriched Indexing

**Branch**: `004-enriched-indexing` | **Date**: 2026-03-18 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/004-enriched-indexing/spec.md`

## Summary

Enhance the existing search indexing pipeline to enrich every chunk with document-level context: a GPT-generated summary (text + vector), and extracted keywords/keyphrases. Update the index schema to include these fields, the semantic configuration to prioritize summary over chunk content, and add a scoring profile that boosts summary matches highest.

## Technical Context

**Language/Version**: Python 3.11  
**Primary Dependencies**: Existing deps (`openai`, `azure-search-documents`) — no new packages needed  
**Changes**: Modify existing services and models, no new services required  
**Target**: Same function app, same `MarkdownToSearchIndex` function

## Constitution Check

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Blob Processing | **PASS** | No trigger changes |
| II. Python V2 Programming Model | **PASS** | No function_app.py changes needed |
| III. Managed Identity & Secure Config | **PASS** | Uses existing DefaultAzureCredential |
| IV. Minimal Dependencies | **PASS** | No new packages — reuses existing `openai` SDK |
| V. Logging & Observability | **PASS** | Log summary generation and keyword extraction |
| VI. SOLID Principles | **PASS** | New enrichment logic goes in a dedicated service; manager orchestrates |
| VII. DRY | **PASS** | Summary/keyword generation reuses existing OpenAI client from embedding_service |

## Files to Modify

| File | Change |
|------|--------|
| `services/enrichment_service.py` | **NEW** — `generate_summary()` and `extract_keywords()` via Azure OpenAI GPT |
| `services/search_setup.py` | Add `summary`, `summary_embedding`, `keywords` fields, second vector profile, updated semantic config, scoring profile |
| `models/search_models.py` | Add `summary`, `summary_embedding`, `keywords` to `SearchDocument` model |
| `managers/search_indexing_manager.py` | Call enrichment service before chunking, pass enrichments to document builder, generate summary embedding |
| `services/__init__.py` | Re-export new enrichment functions |

## Index Schema Changes

### New Fields

| Field | Type | Purpose |
|-------|------|---------|
| `summary` | `Edm.String` | GPT-generated summary of the full markdown document |
| `summary_embedding` | `Collection(Edm.Single)` 3072-dim | Vector embedding of the summary |
| `keywords` | `Collection(Edm.String)` | Extracted keyphrases |

### Updated Semantic Configuration

```
semantic_config:
  content_fields:
    1. summary        ← NEW (first priority)
    2. page_chunk     ← existing (second priority)
  keyword_fields:
    1. keywords       ← NEW
```

### New Scoring Profile

```
scoring_profiles:
  - name: boost_summary
    text_weights:
      summary: 5
      page_chunk: 2
```

### Vector Search

Both `page_embedding` and `summary_embedding` use the same HNSW profile and Azure OpenAI vectorizer (same dimensions, same model).
