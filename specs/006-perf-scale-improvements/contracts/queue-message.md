# Contract: URL Queue Message

**Feature**: `006-perf-scale-improvements`  
**Date**: 2026-03-20  
**Type**: Azure Storage Queue message  
**Queue**: `url-processing` (configurable via `URL_QUEUE_NAME` env var)

## Message Format

Messages are JSON-serialized, then base64-encoded before being sent to the Azure Storage Queue.

### Schema

```json
{
  "url": "https://example.com/some-page",
  "source_blob_name": "urls.txt",
  "line_number": 3
}
```

### Field Definitions

| Field | Type | Required | Description |
|---|---|---|---|
| `url` | `string` | Yes | The full URL to fetch (must be valid HTTP/HTTPS). Validated by Pydantic `HttpUrl` before enqueueing. |
| `source_blob_name` | `string` | Yes | The name of the `.txt` blob that contained this URL. Used for traceability in logs. |
| `line_number` | `int` | Yes | 1-based line number in the source file. Must be ≥ 1. |

### Encoding

1. Producer (`enqueue_url_messages`) serializes the dict to a JSON string.
2. The JSON string is base64-encoded: `base64.b64encode(json.dumps(msg).encode("utf-8")).decode("ascii")`.
3. The base64 string is sent via `QueueClient.send_message()`.

### Decoding

1. Consumer (`ProcessSingleUrl`) receives the raw message body.
2. Attempts base64 decoding first: `base64.b64decode(raw).decode("utf-8")`.
3. Falls back to raw JSON parsing if base64 decoding fails.
4. Parses the JSON to extract `url`, `source_blob_name`, `line_number`.

## Retry & Dead-Letter Semantics

| Setting | Value | Source |
|---|---|---|
| `maxDequeueCount` | 3 | `host.json` `extensions.queues.maxDequeueCount` |
| `visibilityTimeout` | 60 seconds | `host.json` `extensions.queues.visibilityTimeout` |
| Poison queue name | `url-processing-poison` | Azure Functions convention (queue name + `-poison`) |

After 3 failed dequeues, the Azure Functions runtime automatically moves the message to `url-processing-poison`. The poison message has the same body as the original.

## Concurrency Settings

| Setting | Value | Source |
|---|---|---|
| `batchSize` | 1 | `host.json` `extensions.queues.batchSize` |
| `newBatchThreshold` | 0 | `host.json` `extensions.queues.newBatchThreshold` |

Each function instance processes exactly one URL at a time. Auto-scaling provides parallelism across instances (up to 100 on Flex Consumption).

## Example

### Producer (UrlToMarkdown → enqueue)

```text
Input: .txt file with 3 URLs

Line 1: https://example.com
Line 2: https://docs.python.org/3/
Line 3: https://invalid-url

Result:
  - 2 messages enqueued (lines 1 and 2)
  - Line 3 skipped (invalid URL logged)
```

### Consumer (ProcessSingleUrl → process)

```text
Input: Queue message {"url": "https://example.com", "source_blob_name": "urls.txt", "line_number": 1}

Success path:
  1. Fetch https://example.com → HTML
  2. Convert HTML → Markdown
  3. Write example.com.md to markdown-output container (with source_url metadata)
  4. Message deleted from queue

Failure path:
  1. Fetch https://example.com → timeout
  2. Function raises RuntimeError
  3. Message becomes invisible for 60s
  4. Re-dequeued (attempt 2/3)
  5. If fails 3 times → moved to url-processing-poison
```
