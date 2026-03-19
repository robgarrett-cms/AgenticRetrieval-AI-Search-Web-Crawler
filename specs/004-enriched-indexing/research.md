# Research: Enriched Indexing

**Feature**: 004-enriched-indexing  
**Date**: 2026-03-18

## 1. Document Summarization via Azure OpenAI

**Decision**: Use the existing Azure OpenAI GPT deployment (`AOAI_GPT_DEPLOYMENT`) with a system prompt requesting a concise 2-3 sentence summary.

**Rationale**: The `openai` SDK is already installed and the GPT deployment is already configured. A simple `chat.completions.create()` call with a system prompt for summarization is the most straightforward approach. The summary should be concise (2-3 sentences) to keep it within reasonable token limits for embedding.

**Alternatives considered**:
- Azure AI Language summarization: Requires a separate Cognitive Services endpoint, additional dependency
- Local summarization models: Too heavy for a serverless function

## 2. Keyword/Keyphrase Extraction via Azure OpenAI

**Decision**: Use the same GPT model to extract keywords in a single call combined with summarization, returning structured JSON.

**Rationale**: Making one GPT call that returns both summary and keywords is more efficient than two separate calls. The response format: `{"summary": "...", "keywords": ["...", "..."]}`. This avoids an extra Azure AI Language dependency (Text Analytics key phrase extraction).

**Alternatives considered**:
- Azure AI Language Key Phrase Extraction: Separate service, additional dependency, additional latency
- Local NLP (spaCy, RAKE): Would need a new dependency, less accurate than GPT

## 3. Scoring Profile Configuration

**Decision**: Use `TextWeights` with `summary: 5` and `page_chunk: 2`.

**Rationale**: Per the Azure docs, scoring profiles use text weights to boost matches in specific fields. The user requested summary as highest weight and chunk as next. A 5:2 ratio gives strong preference to summary matches while still boosting chunk matches above unweighted fields. This works with keyword search, hybrid search, and alongside semantic reranking (scoring profile executes last per 2025-05-01-preview API).

## 4. Summary Embedding

**Decision**: Use the same `text-embedding-3-large` model and a second vector field (`summary_embedding`) sharing the same HNSW profile.

**Rationale**: Both `page_embedding` and `summary_embedding` use 3072 dimensions from the same model. They can share the same vector search profile (`hnsw_profile`). This allows vector search to match on both chunk-level and document-level semantics.

## 5. Index Migration Strategy

**Decision**: Delete and recreate the index (since this is pre-production).

**Rationale**: Adding new fields, changing semantic config, and adding scoring profiles requires a schema update. Since this is a dev/pre-production environment, the simplest approach is to reset `_resources_verified = False` and let `ensure_search_resources()` detect the missing fields and recreate. For production, an in-place `create_or_update_index` would work since additive schema changes are supported.
