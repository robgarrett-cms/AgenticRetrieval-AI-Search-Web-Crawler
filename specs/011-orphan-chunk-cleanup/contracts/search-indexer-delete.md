# Internal Contract: search_indexer.delete_documents_by_url

**Feature**: 011-orphan-chunk-cleanup  
**Module**: `services/search_indexer.py`

## Function Signature

```python
def delete_documents_by_url(source_url: str) -> tuple[int, int]:
    """Delete all search index documents matching the given source_url.

    Args:
        source_url: The URL whose index documents should be deleted.
                    Must be the exact string stored in the index's source_url field.

    Returns:
        Tuple of (deleted_count, failed_count).
        - deleted_count: number of documents successfully deleted.
        - failed_count: number of documents where deletion failed.
        - Returns (0, 0) when no documents exist for the URL (first-time indexing).

    Raises:
        HttpResponseError: Only after retry exhaustion (3 attempts with exponential backoff).
    """
```

## Behavior Contract

| Condition | Expected Behavior |
|---|---|
| URL has 0 existing index entries | Returns `(0, 0)`, no delete call made |
| URL has N existing index entries, all deleted successfully | Returns `(N, 0)` |
| URL has N entries, K fail to delete | Returns `(N-K, K)`, logs warnings for failures |
| Transient Azure error (429, 5xx) | Retries up to 3 times with exponential backoff |
| source_url contains single quote | Escaped in OData filter (`'` → `''`) |
| Index does not exist | `HttpResponseError` raised after retries |

## Logging Contract

On completion:
```
logger.info(
    "Index documents deleted",
    extra={
        "source_url": source_url,
        "deleted_count": deleted_count,
        "failed_count": failed_count,
    },
)
```

On partial failure:
```
logger.warning(
    "Index document deletion partially failed",
    extra={
        "source_url": source_url,
        "deleted_count": deleted_count,
        "failed_count": failed_count,
    },
)
```
