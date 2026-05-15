# Troubleshooting and Recrawl Guide

This document covers how to diagnose failures in the indexing pipeline and how to re-attempt crawling for URLs that didn't make it into the search index.

> **Audience:** operators of a deployed instance (`func-webcrawler-*` function app + `cosmos-webcrawler-*` Cosmos DB + `srch-webcrawler-*` Azure AI Search + `stwebcrawler*` storage). For local development, see [local-development-and-deployment.md](local-development-and-deployment.md).

---

## 1. Where to look when something fails

The pipeline emits structured records into three places. They tell complementary stories.

### 1.1 Cosmos DB — authoritative per-URL and per-run state

Account: `cosmos-webcrawler-*`, database **`pipeline-logs`**, container **`ingestion-logs`** (partition key `/run_id`).

Each crawl writes:

| Doc type | Cardinality | Purpose |
|---|---|---|
| `run_summary` | 1 per crawl run | Roll-up counters (`urls_indexed`, `urls_index_failed`, `total_chunks`, `search_doc_count`). `status` is `started` while in flight, `completed` after the synchronous `run_crawl` returns. |
| `url_status` | 1 per discovered URL per run | Per-URL state. `current_status ∈ {queued, indexed, failed, skipped}`. The embedded `indexing.embedding`, `indexing.enrichment`, `indexing.chunking`, `indexing.push` sub-docs contain step-level status + error + (for AOAI rate limits) `circuit` and `retry_after_s` fields. |

**Quick KQL-like queries** (use any Cosmos NoSQL client, e.g. Data Explorer in Azure portal):

```sql
-- Latest 5 runs
SELECT TOP 5 c.run_id, c.status, c.urls_indexed, c.urls_index_failed,
       c.total_chunks, c.search_doc_count, c.started_at, c.completed_at
FROM c WHERE c.type = 'run_summary'
ORDER BY c._ts DESC

-- Failures in a specific run (paste run_id)
SELECT c.url, c.current_status, c.indexing.error AS err,
       c.indexing.embedding.status AS embed,
       c.indexing.embedding.circuit AS embed_circuit,
       c.indexing.enrichment.status AS enrich,
       c.indexing.enrichment.circuit AS enrich_circuit
FROM c
WHERE c.type = 'url_status' AND c.run_id = '<RUN_ID>' AND c.current_status = 'failed'
```

A failure with `embedding.status = 'circuit_open'` (or `enrichment.status = 'circuit_open'`) means the Azure OpenAI rate-limit breaker tripped during an indexing burst. The `retry_after_s` field shows how long the breaker had left to cool down. These are transient — the next crawl will retry the URL automatically (see §3).

### 1.2 New polling endpoint — `GET /api/runs/{run_id}`

For programmatic checking without writing Cosmos queries:

```bash
curl --request GET \
  --url https://<FUNC_APP>.azurewebsites.net/api/runs/<RUN_ID> \
  --header 'x-functions-key: <FUNCTION_KEY>'
```

Response body (truncated):

```jsonc
{
  "run_id": "14ab17e6-d21e-4e48-9ce7-31f178daabe3",
  "summary_status": "completed",
  "urls_indexed": 151,
  "urls_index_failed": 0,
  "total_chunks": 3079,
  "search_doc_count": 4204,
  "url_status_counts": {
    "indexed": 151,
    "failed": 0,
    "skipped": 252,
    "queued": 0,
    "total": 403
  },
  "terminal_status": "success",   // pending | success | failed
  "failed_urls": [ /* up to 50 samples with .error, .embedding_status, .embedding_circuit, ... */ ]
}
```

`terminal_status` is the polling answer:

- **`pending`** — the synchronous crawl finished but blob-triggered indexing is still draining, OR some `url_status` docs are still `queued`. Poll again in 30–60s.
- **`success`** — every URL reached a terminal state and none failed.
- **`failed`** — every URL reached a terminal state and at least one failed. Inspect `failed_urls[]` for the reason.

Recommended polling cadence: 30s while `pending`, stop on first `success` or `failed`.

### 1.3 App Insights — live exception traces

Resource: `appi-webcrawler-*`. Triggers and managers log structured records via the Python logger.

Useful KQL queries (Logs blade):

```kql
// Indexing failures in the last hour
traces
| where timestamp > ago(1h)
| where customDimensions.source_file_name != ""
| where message has "Indexing failed" or message has "Embedding generation failed"
| project timestamp, message, source_file_name = customDimensions.source_file_name,
          error = customDimensions.error
| order by timestamp desc

// Circuit-open events
traces
| where timestamp > ago(1h)
| where message has "circuit breaker" or message has "Circuit breaker"
| project timestamp, message, customDimensions
| order by timestamp desc

// Exceptions from a specific run_id
union traces, exceptions
| where timestamp > ago(1h)
| where customDimensions.run_id == "<RUN_ID>"
| order by timestamp desc
```

### 1.4 Storage — the durable source of truth

Account: `stwebcrawler*`, container **`markdown/`**. Each `<hash>.md` blob's user metadata carries:

- `source_url` — the original URL
- `content_hash` — SHA-256 of the fetched markdown body

**When indexing fails, the pipeline clears the blob's `content_hash`** (see [function_app.py](../function_app.py) → `clear_blob_content_hash`). That's the audit trail for "this URL still needs to land in the search index" — the next crawl will see an empty hash, re-fetch the page, write a new blob, and re-trigger indexing.

---

## 2. Common failure modes

| Symptom in `url_status` | Likely cause | What to do |
|---|---|---|
| `indexing.embedding.status = 'circuit_open'` | AOAI 429 burst overflow — token bucket + circuit breaker did their job. | Trigger a recrawl (§3). Failed URLs auto-retry. If recurring, raise `EMBEDDING_*` env settings (see [embedding_service.py](../services/embedding_service.py) for `EMBEDDING_CONCURRENCY`, `EMBEDDING_BUCKET_*`, `EMBEDDING_CB_*`) or request a TPM quota increase for `text-embedding-3-large`. |
| `indexing.enrichment.status = 'circuit_open'` | AOAI 429 on the GPT enrichment path. | Same as above with `ENRICHMENT_*` env settings (defaults sized for gpt-4.1 at 200K TPM). |
| `indexing.error` contains `InvalidDocumentKey` | Should not happen any more — fixed by [services/search_indexer.py](../services/search_indexer.py) (`"d"` prefix on document ids). If you see it, the function app is on an old code build. Redeploy. |
| `current_status = 'failed'`, `chunking.chunk_count = 0` | Page produced no usable markdown (empty page, mostly nav, robots.txt block). | Inspect the URL manually. If it's not a real content page, no action needed. |
| `urls_indexed = 0, urls_index_failed = 0, total_chunks > 0` | EventGrid blob trigger never fired or worker process died mid-batch. | Check Function App platform logs in the portal (Diagnose and solve problems → Function Execution and errors). Restart the function app if needed. |
| Recurring `RetryError[<Future ... RateLimitError>]` (pre–circuit-breaker behaviour) | Old build deployed. | Redeploy. The current code surfaces `circuit_open` instead. |

---

## 3. Triggering a recrawl

The pipeline is idempotent at the URL level: any URL whose blob `content_hash` is empty (cleared by a prior failure) gets re-fetched and re-indexed on the next run, while already-indexed URLs are skipped via the hash check. There are three ways to kick a recrawl.

### 3.1 Targeted recrawl of only the previously-failed URLs (recommended)

Because failures already cleared `content_hash`, simply invoke the crawl endpoint again — only the failed URLs will be re-fetched; everything else is skipped.

```bash
# Use the function key from `az functionapp keys list -n <FUNC_APP> -g <RG> --query functionKeys.default -o tsv`
curl --request POST \
  --url https://<FUNC_APP>.azurewebsites.net/api/crawl \
  --header 'x-functions-key: <FUNCTION_KEY>'
```

The endpoint uses the `CRAWL_DOMAINS` app setting if no body is supplied. Then poll the new `run_id` (returned in the response body or visible in the latest `run_summary` doc) via `GET /api/runs/{run_id}` until `terminal_status` is `success` or `failed`.

> **Concurrency guard:** the endpoint returns HTTP 409 if a crawl is already in progress (see [function_app.py](../function_app.py) → `has_active_crawl_run`). Wait for the current run to finish before retrying.

### 3.2 Force a full recrawl of every URL

To re-fetch and re-index every URL regardless of `content_hash`:

```bash
curl --request POST \
  --url https://<FUNC_APP>.azurewebsites.net/api/crawl \
  --header 'x-functions-key: <FUNCTION_KEY>' \
  --header 'Content-Type: application/json' \
  --data '{"force_recrawl": true}'
```

You can also override domains:

```bash
curl --request POST \
  --url https://<FUNC_APP>.azurewebsites.net/api/crawl \
  --header 'x-functions-key: <FUNCTION_KEY>' \
  --header 'Content-Type: application/json' \
  --data '{"domains": ["https://example.com"], "force_recrawl": true}'
```

### 3.3 Targeted recrawl of one URL via `ProcessSingleUrl`

Useful for ad-hoc reprocessing of a single page. See [function_app.py](../function_app.py) → `ProcessSingleUrl` for the contract.

### 3.4 Nuclear option — clear all state and recrawl

Use only when the search index is corrupt or you want a clean baseline. The `clear-data.ps1` helper deletes blobs, Cosmos logs, and the search index:

```powershell
cd scripts
./clear-data.ps1 -ResourceGroup <RG> -SkipConfirm
```

Then invoke `POST /api/crawl` to seed a fresh run.

---

## 4. Quick reference — helper scripts in this repo

| Script | Purpose |
|---|---|
| [scripts/check_cb_run.py](../scripts/check_cb_run.py) | Print latest runs + sample `circuit_open` events + failure breakdown by step. |
| [scripts/monitor_crawl.py](../scripts/monitor_crawl.py) | Poll Cosmos every N seconds until the latest run's counters stabilise. |
| [scripts/wait_index_stable.py](../scripts/wait_index_stable.py) | Poll Azure AI Search `/$count` until it stops growing — useful to confirm the async indexing tail finished. |
| [scripts/clear-data.ps1](../scripts/clear-data.ps1) | Wipe all per-instance state (blobs, Cosmos logs, search index). Idempotent. |
| [scripts/assign-roles.ps1](../scripts/assign-roles.ps1) | Re-apply RBAC role assignments after manual scope changes. |

All Python helpers expect the `.venv` to be activated and use `DefaultAzureCredential`.

---

## 5. Tuning knobs (no redeploy required for env-only changes)

These app settings are **declared in [deploy/infra/modules/functionapp.bicep](../deploy/infra/modules/functionapp.bicep)**, so they survive `deploy.ps1` re-runs. To change them on a live deployment without rebuilding the zip, edit the value via Azure Portal → Function App → Environment variables, or run `az functionapp config appsettings set -g <RG> -n <FUNC_APP> --settings KEY=VALUE`. Updating any app setting triggers an automatic restart that reloads the new value across every worker process.

Each worker process gets its **own** token bucket + semaphore (they are in-process singletons). On Flex Consumption the runtime spins up multiple worker processes during an EventGrid blob-trigger burst, so the **aggregate** throughput is `N_workers × refill_per_sec`. Defaults are sized for ~5 workers worst case to stay under `text-embedding-3-large` (594K TPM) and `gpt-4.1` (200K TPM) caps in `northcentralus`. Raise these only when you have a TPM quota increase **and** confirm the worker count from App Insights.

| Setting | Bicep default | Meaning |
|---|---|---|
| `EMBEDDING_PARALLELISM` | `4` (code default) | Thread-pool size for the per-URL embedding fan-out (multiple batches per URL). |
| `EMBEDDING_CONCURRENCY` | `2` | Process-wide semaphore on simultaneous AOAI embedding HTTP calls. |
| `EMBEDDING_BUCKET_CAPACITY` | `8000` | Token-bucket burst capacity. |
| `EMBEDDING_BUCKET_REFILL_PER_SEC` | `1500` | Steady-state token refill. Aggregate `N_workers × 1500` ≤ 594K TPM ÷ 60s × 80% ≈ 7920 tok/s. |
| `EMBEDDING_CB_THRESHOLD` | `8` | Consecutive 429/timeouts before the embedding breaker opens. |
| `EMBEDDING_CB_COOLDOWN` | `45` | Seconds the breaker stays open before probing. |
| `ENRICHMENT_CONCURRENCY` | `2` | Semaphore on simultaneous AOAI GPT enrichment calls. |
| `ENRICHMENT_BUCKET_CAPACITY` | `5000` | Token-bucket burst for GPT. |
| `ENRICHMENT_BUCKET_REFILL_PER_SEC` | `500` | Aggregate `N_workers × 500` ≤ 200K TPM ÷ 60s × 80% ≈ 2660 tok/s. |
| `ENRICHMENT_CB_THRESHOLD` | `8` | Consecutive 429/timeouts before the GPT breaker opens. |
| `ENRICHMENT_CB_COOLDOWN` | `45` | Seconds the GPT breaker stays open. |
| `CRAWL_MAX_DOMAIN_PARALLELISM` | `4` (code default) | Concurrent domains in one `/api/crawl` invocation. |

**When to raise these:** if you see `_FetchSucceeded` or `_FetchSkipped` counters growing in run_summary but `urls_indexed` lags behind (i.e. capacity headroom on AOAI is going unused), bump `EMBEDDING_BUCKET_REFILL_PER_SEC` first. **When to lower these:** if you see a fresh burst still tripping the breaker (many `circuit_open` events in the first 60s of a crawl), drop the refill rate or `EMBEDDING_CONCURRENCY` until the burst stays under TPM.

**Keep Bicep and live settings in sync.** Override changes are wiped by the next `deploy.ps1` run unless you also update the Bicep module.
