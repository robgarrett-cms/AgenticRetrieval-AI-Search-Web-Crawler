# Quickstart: Cosmos DB Pipeline Logging

**Feature**: 014-cosmos-pipeline-logging | **Date**: 2026-04-12

## Prerequisites

- Azure Functions Core Tools v4
- Python 3.11+
- Azure CLI (`az`) with Bicep
- An Azure subscription with permissions to create Cosmos DB + Storage + Function App resources

## Deploy Infrastructure

```powershell
# From repo root
.\deploy\deploy.ps1 -ResourceGroup <rg-name> -Location <location> -Suffix <suffix>
```

This provisions the Cosmos DB account, database, containers, RBAC assignments, Function App settings, and Blob Storage fallback container in one run.

## Local Development (without Cosmos DB)

1. Copy `local.settings.sample.json` to `local.settings.json`
2. Leave `COSMOS_ENDPOINT` empty — logging falls through to Blob Storage / console
3. Run `func start` — pipeline works normally, logs go to console with `run_id` context

## Local Development (with Cosmos DB)

1. Copy `local.settings.sample.json` to `local.settings.json`
2. Set `COSMOS_ENDPOINT` to your Cosmos DB endpoint
3. Set `COSMOS_DATABASE_NAME` to `pipeline-logs`
4. Ensure your local identity has Cosmos DB Built-in Data Contributor role
5. Run `func start`

## Verify Logging Works

### Ingestion

```bash
# Trigger a crawl
curl -X POST http://localhost:7071/api/crawl \
  -H "Content-Type: application/json" \
  -d '{"seed_urls": ["https://example.com"]}'

# Response includes run_ids
# {"status": "completed", "run_ids": ["<uuid>"], "results": [...]}
```

Then query Cosmos DB:
- Container: `ingestion-logs`
- Query: `SELECT * FROM c WHERE c.run_id = '<uuid-from-response>'`
- Expect: 1 `run_summary` doc + N `url_status` docs

### Query

```bash
curl -X POST http://localhost:7071/api/search \
  -H "Content-Type: application/json" \
  -d '{"question": "What is example.com about?"}'
```

Then query Cosmos DB:
- Container: `query-logs`
- Query: `SELECT * FROM c ORDER BY c.timestamp DESC`
- Expect: document with full question, answer, references, and timing

## Verify Fallback Behavior

To test Tier 2 (Blob) fallback:
1. Set `COSMOS_ENDPOINT` to an invalid URL
2. Trigger a crawl
3. Check the `pipeline-logs` Blob container for JSON files at path `ingestion-logs/YYYY-MM-DD/<uuid>.json`

To test Tier 3 (Console) fallback:
1. Set `COSMOS_ENDPOINT` to invalid, AND ensure Blob Storage is unreachable
2. Trigger a crawl
3. Check console output for `logger.error` entries with full JSON payloads

## Key Console Log Indicators

| Log Message | Meaning |
|-------------|---------|
| `LOG_ENQUEUED` | Compact summary logged synchronously before queue put (belt-and-suspenders) |
| `Cosmos write succeeded` | Tier 1 success |
| `Cosmos write failed after retries — falling back to blob` | Tier 2 activated |
| `Blob fallback also failed — emitting to console` | Tier 3 activated |
