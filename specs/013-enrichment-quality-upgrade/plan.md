# Implementation Plan: Enrichment & Retrieval Quality Upgrade

**Branch**: `013-enrichment-quality-upgrade` | **Date**: 2026-04-11 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/013-enrichment-quality-upgrade/spec.md`

## Summary

Replace the generic 5-10 sentence enrichment summary with a proposition-based narrative (10-20 sentences + 20-40 atomic facts) plus structured entity extraction (organizations, programs, dates, locations, regulations). Rebalance search scoring to prioritize chunk text over summary. Harden the answer prompt with facts-only behavior, polite decline, and prompt injection protection. Add 6 new structured entity fields to the search index. Breaking change requiring index recreation.

## Technical Context

**Language/Version**: Python 3.11+
**Primary Dependencies**: `openai` (GPT enrichment), `azure-search-documents` (index schema), `tenacity` (retry), `tiktoken` (token truncation)
**Storage**: Azure AI Search (index with 6 new entity fields), Azure Blob Storage (unchanged)
**Testing**: pytest with mocked GPT responses
**Target Platform**: Azure Functions v4 (Python V2 programming model)
**Project Type**: Serverless web-service (Azure Functions)
**Performance Goals**: Enrichment adds ~2x tokens per document (~$0.01/doc); retrieval accuracy for specific queries improves from ~0% to 90%+
**Constraints**: Breaking change -- index must be deleted and recreated via clear-data.ps1
**Scale/Scope**: ~300 URLs per domain; enrichment runs once per document during queue worker processing

## Constitution Check

| Principle | Status | Notes |
|-----------|--------|-------|
| I. Event-Driven Processing | PASS | No new triggers. Enrichment changes are in services/prompts layer |
| II. Python V2 Programming Model | PASS | No changes to function_app.py |
| III. Managed Identity & Secure Configuration | PASS | No new secrets. REASONING_EFFORT from env var |
| IV. Minimal Dependencies | PASS | No new packages. Uses existing openai, azure-search-documents |
| V. Logging & Observability | PASS | Enrichment logs include proposition count, entity counts |
| VI. SOLID Principles | PASS | Enrichment service (SRP: enrichment), search_setup (SRP: schema), prompts (SRP: prompt text) |
| VII. DRY | PASS | Enrichment prompt is single source of truth for summary/entity/proposition format |
| VIII. Resilience & Rate-Limit Protection | PASS | Enrichment retry increased to 8 attempts with exponential backoff (multiplier=2, min=4s, max=120s). json.JSONDecodeError added to retry types. host.json: batchSize=2, maxDegreeOfParallelism=2 to prevent GPT rate-limit contention |
| IX. Thread-Safety & Concurrency | PASS | No new shared mutable state |
| X. Client Caching | PASS | Existing cached AzureOpenAI client unchanged |

**GATE RESULT**: All 10 principles pass.

## Project Structure

### Source Code (repository root)

```text
managers/
    search_indexing_manager.py   # MODIFIED -- push 6 new fields per chunk
models/
    search_models.py             # MODIFIED -- DocumentEnrichment + entity fields
prompts/
    enrichment.py                # MODIFIED -- new 4-field prompt (narrative + propositions + entities + keywords)
    knowledge_base.py            # MODIFIED -- hardened answer instructions
services/
    enrichment_service.py        # MODIFIED -- parse propositions + entities, concatenate summary, 8-retry
    search_setup.py              # MODIFIED -- 6 new index fields, rebalanced scoring, reordered semantic config
local.settings.sample.json       # MODIFIED -- REASONING_EFFORT: low
host.json                        # MODIFIED -- batchSize: 2, maxDegreeOfParallelism: 2 (prevent GPT rate-limit contention)
```

**Structure Decision**: 8 files modified, 0 new files. All changes are within existing modules -- no new services or managers needed.
