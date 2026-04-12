# Contract: Enrichment GPT Response Schema

**Feature**: 013-enrichment-quality-upgrade
**Producer**: Azure OpenAI GPT-4.1 (via enrichment_service.py)
**Consumer**: enrichment_service.enrich_document()

## Response Format

```json
{
  "summary": "CMS published a page about crushing fraud, waste, and abuse...",
  "propositions": [
    "On February 25, 2026, CMS implemented a six-month nationwide enrollment moratorium on certain DMEPOS suppliers.",
    "DMEPOS stands for Durable Medical Equipment, Prosthetics, Orthotics, and Supplies.",
    "Any initial or change in majority ownership (CIMO) applications submitted by DMEPOS suppliers after the moratorium will be denied."
  ],
  "entities": {
    "organizations": ["CMS", "HHS OIG", "Milliman Inc"],
    "programs": ["DMEPOS enrollment moratorium", "Hospice Election Notification pilot", "IDea Challenge"],
    "dates": ["2026-02-25", "2025-05", "2025-12"],
    "locations": ["Nevada", "California", "San Francisco", "New York City"],
    "regulations": ["Federal Register 2026-03971"]
  },
  "keywords": ["DMEPOS", "enrollment moratorium", "CMS fraud", "hospice election", "2026-02-25"]
}
```

## Field Contract

| Field | Type | Required | Default if Missing | Description |
|-------|------|----------|-------------------|-------------|
| summary | string | Yes | content[:500] | 10-20 sentence narrative with acronyms, dates, program names |
| propositions | array of strings | No | [] | 20-40 atomic self-contained factual statements |
| entities | object | No | {all keys: []} | Structured entity extraction |
| entities.organizations | array of strings | No | [] | Organization/agency names |
| entities.programs | array of strings | No | [] | Program/policy/initiative names |
| entities.dates | array of strings | No | [] | Dates in YYYY-MM-DD format |
| entities.locations | array of strings | No | [] | Geographic locations |
| entities.regulations | array of strings | No | [] | Regulatory references |
| keywords | array of strings | Yes | [] | 15-30 search keywords |

## Parsing Rules

1. Strip markdown code fences if present (```` ``` ````)
2. Parse JSON with `json.loads()`
3. Use `.get()` with defaults for all fields
4. For `entities`, use `.get("entities", {})` then `.get()` each sub-key with `[]` default
5. If JSON parsing fails entirely, fall back to: summary = content[:500], all other fields = empty defaults
