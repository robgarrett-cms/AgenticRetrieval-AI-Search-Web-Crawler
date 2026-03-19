# Tasks: Enriched Indexing

**Input**: Design documents from `/specs/004-enriched-indexing/`
**Prerequisites**: plan.md, spec.md, research.md, data-model.md

**Organization**: Tasks grouped by user story.

## Phase 1: Setup

- [x] T001 Add `REASONING_EFFORT` env var to `local.settings.json` and `local.settings.sample.json` (default: `medium`)

---

## Phase 2: Foundational — New Service & Model Updates

- [x] T002 Create `services/enrichment_service.py` — `enrich_document(content: str) -> DocumentEnrichment` that makes a single GPT call returning summary + keywords as structured JSON, then generates summary embedding (FR-001, FR-002, FR-003)
- [x] T003 Add `DocumentEnrichment` Pydantic model to `models/search_models.py` — `summary: str`, `keywords: list[str]`, `summary_embedding: list[float]`
- [x] T004 Update `SearchDocument` in `models/search_models.py` — add `summary: str`, `summary_embedding: list[float]`, `keywords: list[str]` fields
- [x] T005 Update `models/__init__.py` to re-export `DocumentEnrichment`
- [x] T006 Update `services/__init__.py` to re-export `enrich_document` from `enrichment_service`

---

## Phase 3: User Story 1 — Enrich Chunks with Summary & Keywords (Priority: P1) 🎯 MVP

- [x] T007 [US1] Update `managers/search_indexing_manager.py` — call `enrich_document(content)` before chunking, attach `summary`, `summary_embedding`, `keywords` to every search document in the push loop

---

## Phase 4: User Story 2 — Index Schema, Semantic Config & Scoring Profile (Priority: P1)

- [x] T008 [US2] Update `services/search_setup.py` index creation — add `summary` (Edm.String), `summary_embedding` (Collection(Edm.Single) 3072-dim, hnsw_profile), `keywords` (Collection(Edm.String)) fields
- [x] T009 [US2] Update `services/search_setup.py` semantic config — `summary` as first content field, `page_chunk` as second, `keywords` as keyword field
- [x] T010 [US2] Update `services/search_setup.py` — add `ScoringProfile` named `boost_summary` with `TextWeights`: `summary=5`, `page_chunk=2`
- [x] T011 [US2] Update `services/search_setup.py` knowledge base creation — add `retrieval_reasoning_effort` from `REASONING_EFFORT` env var, map string to SDK constant
- [x] T012 [US2] Reset `_resources_verified` flag — since schema changed, existing index must be recreated (delete old index first or instruct user to delete)

---

## Phase 5: Polish

- [x] T013 Verify all imports and test enrichment service locally
