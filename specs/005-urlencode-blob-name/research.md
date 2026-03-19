# Research: Source URL Blob Metadata

**Feature**: 005-urlencode-blob-name  
**Date**: 2026-03-19

## R1: Setting Blob Metadata via `azure-storage-blob` `upload_blob`

**Question**: Can blob metadata be set in the same `upload_blob` call, or is a separate API call required?

**Finding**: The `BlobClient.upload_blob()` method accepts a `metadata` keyword argument — a `dict[str, str]` — that is set atomically with the blob content in a single HTTP request (Put Blob). No separate call is needed.

**Decision**: Use the `metadata` parameter of `upload_blob` in `write_markdown_blob`.

**Rationale**: Single-call is simpler, atomic (no partial state), and avoids an extra HTTP round trip.

**Alternatives considered**:
- `set_blob_metadata()` after upload: Extra HTTP call, risk of partial state if the second call fails.
- Custom HTTP headers: Non-standard, not queryable.

## R2: Reading Blob Metadata from Azure Functions Blob Trigger

**Question**: Does `func.InputStream` (blob trigger binding) expose blob metadata?

**Finding**: `func.InputStream` exposes only `name`, `length`, `uri`, and the stream content. It does NOT expose blob metadata. The Azure Functions Python V2 SDK does not provide a metadata accessor on the input binding.

**Decision**: The search indexing manager will use `BlobClient` from `azure-storage-blob` to read blob properties (including metadata) using the blob name and container. Add a `read_blob_metadata` function to `blob_service.py`.

**Rationale**: This is the standard pattern for reading metadata in Azure Functions when the binding doesn't expose it. The `BlobClient.get_blob_properties()` call returns metadata in a single HTTP request.

**Alternatives considered**:
- Pass metadata via a different trigger (e.g., Event Grid event data): Event Grid blob events include `url` but not custom metadata. Would require a different event schema.
- Store source URL in blob content (frontmatter): Would require parsing logic and change the markdown format downstream consumers expect.

## R3: Blob Metadata Key Naming Conventions

**Question**: Are there naming constraints for blob metadata keys?

**Finding**: Azure Blob Storage metadata keys must be valid C# identifiers and are case-insensitive. Underscores are allowed. `source_url` is a valid metadata key name. Keys are limited to 8 KB total (all key-value pairs combined).

**Decision**: Use `source_url` as the metadata key name.

**Rationale**: Clear, descriptive, valid per Azure constraints, and consistent with the existing `source_url` field name used throughout the codebase (models, search index).

**Alternatives considered**:
- `sourceUrl` (camelCase): Valid but inconsistent with Python/codebase conventions.
- `source-url` (kebab-case): Not a valid C# identifier; would be rejected by the SDK.

## R4: Backward Compatibility

**Question**: How should the search indexer handle blobs that don't have `source_url` metadata (pre-existing blobs)?

**Decision**: No backward compatibility required. The search indexer will read `source_url` from blob metadata unconditionally. Pre-existing blobs without metadata are out of scope.

**Rationale**: User confirmed no backward compatibility is needed. This simplifies the implementation — no fallback logic required.

## R5: Impact on `func.InputStream` URI for Metadata Read

**Question**: How does the indexer know which blob to query for metadata?

**Finding**: The `func.InputStream` provides `myblob.uri` which is the full blob URL. This can be used directly with `BlobClient.from_blob_url()` to read properties. Alternatively, the container name (from env var) and blob name (parsed from trigger) can construct the client.

**Decision**: Use `_get_blob_service_client().get_blob_client(container, blob_name)` to read metadata, matching the existing pattern in `blob_service.py`.

**Rationale**: Consistent with existing code patterns. Avoids parsing the URI.

**Alternatives considered**:
- `BlobClient.from_blob_url(myblob.uri)`: Works but depends on the URI format from the trigger, which could vary across environments.
