# Contract: Queue Message Schema

**Feature**: 012-crawl-queue-fanout  
**Queue**: `url-processing`  
**Producer**: `domain_crawl_manager.py` → `queue_service.enqueue_url_messages()`  
**Consumer**: `function_app.py` → `ProcessSingleUrl` trigger → `url_processing_manager.process_single_url()`

## Message Format

```json
{
  "url": "https://example.com/page1",
  "domain": "example.com"
}
```

## Encoding

1. Producer serializes the dict to a JSON string
2. JSON string is UTF-8 encoded
3. UTF-8 bytes are base64-encoded
4. Base64 string is sent via `QueueClient.send_message()`
5. Consumer receives the raw body, attempts base64 decode, then JSON parse (matching existing `ProcessSingleUrl` pattern)

## Field Contract

| Field | Type | Required | Constraints | Description |
|-------|------|----------|-------------|-------------|
| `url` | string | Yes | Valid HTTP(S) URL | The URL to fetch, convert, and store |
| `domain` | string | Yes | Non-empty | The seed domain (e.g., `example.com`) for blob naming |

## Visibility & Retry

- **Visibility timeout**: Default (30 seconds) — controlled by Azure Functions runtime
- **Max dequeue count**: Configured in `host.json` (`maxDequeueCount`, default 5)
- **Poison queue**: `url-processing-poison` (auto-created by runtime)
- **Message TTL**: Default (7 days)

## Idempotency

Queue messages are idempotent via content hash checking:
- If the URL was already processed and content is unchanged → worker skips (no blob write)
- If the URL was already processed and content changed → worker deletes old data and reprocesses
- Duplicate messages for the same URL are safe — second worker detects unchanged hash
