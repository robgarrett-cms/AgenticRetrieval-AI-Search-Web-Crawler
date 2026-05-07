# Quickstart: Performance & Scalability Improvements

**Feature**: `006-perf-scale-improvements`  
**Date**: 2026-03-20

## Prerequisites

- Python 3.11+
- Azure Functions Core Tools v4
- Azure CLI (`az login` completed)
- Existing Azure resources: Storage Account, AI Search, Azure OpenAI
- Required RBAC roles assigned (see [architecture.md](../../docs/architecture.md))

## Step 1: Install Updated Dependencies

```bash
pip install -r requirements.txt
```

New dependencies: `azure-storage-queue==12.12.0`, `tenacity>=8.2.0`.

## Step 2: Add URL_QUEUE_NAME to Local Settings

Add this key to your `local.settings.json` under `Values`:

```json
"URL_QUEUE_NAME": "url-processing"
```

Or copy the updated sample:

```bash
cp local.settings.sample.json local.settings.json
# Edit with your Azure resource values
```

## Step 3: Run the Function App

```bash
func host start
```

You should see **4 functions** registered:

```text
Functions:
    UrlToMarkdown: blobTrigger
    ProcessSingleUrl: queueTrigger
    MarkdownToSearchIndex: blobTrigger
    SearchQuery: [POST] http://localhost:7071/api/search
```

## Step 4: Test the Pipeline

1. Create a text file with URLs:

   ```text
   https://example.com
   https://docs.python.org/3/library/functions.html
   ```

2. Upload it to the `url-input` container:

   ```bash
   az storage blob upload \
     --account-name <your-storage-account> \
     --container-name url-input \
     --file urls.txt \
     --name urls.txt \
     --auth-mode login
   ```

3. Watch the function app console:
   - `UrlToMarkdown` triggers and enqueues 2 messages (completes in <1 second)
   - `ProcessSingleUrl` triggers twice (one per URL), fetches and stores markdown
   - `MarkdownToSearchIndex` triggers twice (one per `.md` blob), indexes to AI Search

4. Query the index:

   ```bash
   curl -X POST http://localhost:7071/api/search \
     -H "Content-Type: application/json" \
     -d '{"question": "What does this content cover?"}'
   ```

## Step 5: Verify Scalability Features

### Check Queue Processing

```bash
# List messages in the queue (should be empty after processing)
az storage message peek \
  --account-name <your-storage-account> \
  --queue-name url-processing \
  --auth-mode login
```

### Check Poison Queue (for failed URLs)

```bash
az storage message peek \
  --account-name <your-storage-account> \
  --queue-name url-processing-poison \
  --auth-mode login
```

### Verify host.json Concurrency Settings

The `host.json` now includes:

```json
{
  "extensions": {
    "queues": {
      "batchSize": 1,
      "maxDequeueCount": 3,
      "visibilityTimeout": "00:01:00"
    },
    "blobs": {
      "maxDegreeOfParallelism": 5
    }
  }
}
```

- `batchSize: 1` — one URL per function invocation
- `maxDequeueCount: 3` — retry failed URLs 3 times before poison queue
- `maxDegreeOfParallelism: 5` — max 5 concurrent `MarkdownToSearchIndex` per instance

## Key Changes from Previous Version

| Before | After |
|---|---|
| `UrlToMarkdown` processes URLs sequentially in a loop | `UrlToMarkdown` parses + enqueues; `ProcessSingleUrl` processes one URL each |
| 3 functions | 4 functions |
| No retry on AOAI/Search API calls | Exponential backoff retry (tenacity) on all external API calls |
| `_resources_verified` flag without lock | Double-checked locking with `threading.Lock` |
| `upload_documents` (not upsert) | `merge_or_upload_documents` (true upsert) |
| `on_error` callback defined but not wired | Failure count derived from `IndexingResult` list returned by cached `SearchClient.merge_or_upload_documents` |
| All embeddings in one API call | Batched (16 per request); batches dispatched in parallel (default 4 workers) |
| All documents pushed in one call | Batched (100 per request) via cached `SearchClient` |
| New client created per invocation | All Azure SDK clients are module-level singletons |
| Char-based content truncation | Token-based truncation (tiktoken; encoder cached at module load) |
| `summary_embedding` field on every chunk | Removed — chunk-level `page_embedding` is sufficient for KB retrieval |
| Sequential enrich → chunk → embed → push | Chunk first; then `enrich` ‖ `embed` concurrently; then push |
| AOAI SDK auto-retries (compounds with tenacity) | `max_retries=0` on AOAI clients; tenacity is the sole retry owner |
