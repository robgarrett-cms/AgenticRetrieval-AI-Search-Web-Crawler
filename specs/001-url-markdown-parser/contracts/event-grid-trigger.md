# Contract: Event Grid Blob Trigger Interface

**Feature**: 001-url-markdown-parser  
**Date**: 2026-03-18  
**Type**: Azure Function Event Grid Trigger

## Trigger Contract

This function is triggered by Azure Event Grid when a blob is created in the input container. The function does not expose an HTTP API — its only interface is the Event Grid event subscription.

### Event Grid Event Schema

The function receives an `EventGridEvent` with the following relevant fields:

```json
{
  "eventType": "Microsoft.Storage.BlobCreated",
  "subject": "/blobServices/default/containers/url-input/blobs/urls.txt",
  "data": {
    "api": "PutBlob",
    "blobUrl": "https://<account>.blob.core.windows.net/url-input/urls.txt",
    "contentType": "text/plain",
    "contentLength": 128,
    "blobType": "BlockBlob",
    "url": "https://<account>.blob.core.windows.net/url-input/urls.txt"
  }
}
```

### Input Contract (Blob Content)

The input blob MUST be a UTF-8 encoded text file with:
- One URL per line
- `http://` or `https://` scheme
- Empty lines and whitespace-only lines are ignored
- Lines that are not valid URLs are skipped and logged

**Example**:
```text
https://example.com
https://docs.python.org/3/library/functions.html

https://httpx.readthedocs.io/en/latest/
```

### Output Contract (Blob Content)

For each successfully processed URL, one markdown file is written to the output container:

- **Container**: Configured via `OUTPUT_CONTAINER_NAME` environment variable
- **Blob name**: Sanitized from the source URL (e.g., `example.com.md`, `docs.python.org-3-library-functions.html.md`)
- **Content-Type**: `text/markdown; charset=utf-8`
- **Encoding**: UTF-8
- **Content**: Valid markdown converted from the page's HTML body

### Configuration Contract (Environment Variables)

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `STORAGE_ACCOUNT_NAME` | Yes | — | Azure Storage account name for input/output |
| `INPUT_CONTAINER_NAME` | Yes | — | Container name for input `.txt` files |
| `OUTPUT_CONTAINER_NAME` | Yes | — | Container name for output `.md` files |
| `URL_FETCH_TIMEOUT_SECONDS` | No | `30` | HTTP timeout per URL fetch |
| `MAX_CONTENT_SIZE_BYTES` | No | `5242880` (5 MB) | Maximum page size to process |
| `USER_AGENT` | No | `AgenticRetrieval-WebCrawler/1.0` | User-Agent header for HTTP requests |

### Logging Contract

Every invocation produces structured log entries:

| Event | Level | Fields |
|-------|-------|--------|
| Function triggered | INFO | `source_blob_name` |
| URL processing started | INFO | `url`, `line_number` |
| URL processed successfully | INFO | `url`, `output_blob_name`, `content_length` |
| URL processing failed | WARNING | `url`, `error_type`, `error_message`, `http_status_code` |
| Line skipped (not a URL) | WARNING | `line_number`, `content` (truncated), `reason` |
| Processing complete | INFO | `source_blob_name`, `total_urls`, `successful_count`, `failed_count`, `processing_time_seconds` |

### Error Behavior

- **Partial failure**: If some URLs fail, the function still succeeds (returns normally). Failed URLs are logged but do not cause the function to throw.
- **Total failure**: If the input blob cannot be read (permissions, missing blob), the function throws and Azure Functions runtime retries per Event Grid retry policy.
- **Empty file**: Logged as warning, function returns normally with zero results.
