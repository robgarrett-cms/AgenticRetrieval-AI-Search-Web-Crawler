"""Monitor an in-flight crawl run by polling Cosmos every interval (parametrized account)."""
import os, sys, time
from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential

# Override via env or first arg
ACCOUNT = os.environ.get("COSMOS_ACCOUNT", "cosmos-webcrawler-0qs1")
ENDPOINT = f"https://{ACCOUNT}.documents.azure.com:443/"
DB = "pipeline-logs"
CONT = "ingestion-logs"

INTERVAL = int(sys.argv[1]) if len(sys.argv) > 1 else 45
MAX_POLLS = int(sys.argv[2]) if len(sys.argv) > 2 else 12

client = CosmosClient(ENDPOINT, credential=DefaultAzureCredential())
container = client.get_database_client(DB).get_container_client(CONT)


def q(query, params=None):
    return list(container.query_items(query=query, parameters=params or [], enable_cross_partition_query=True))


last_snapshot = None
stable = 0
for poll in range(1, MAX_POLLS + 1):
    runs = q(
        "SELECT TOP 1 c.run_id, c.status, c.urls_indexed, c.urls_index_failed, "
        "c.urls_skipped, c.total_chunks, c.search_doc_count, c._ts, c.urls_enqueued "
        "FROM c WHERE c.type='run_summary' ORDER BY c._ts DESC"
    )
    if not runs:
        print(f"[poll {poll}] no runs yet")
        time.sleep(INTERVAL)
        continue
    r = runs[0]
    rid = r["run_id"]
    cb = q(
        "SELECT VALUE COUNT(1) FROM c WHERE c.run_id=@rid AND c.type='url_status' AND "
        "(c.indexing.embedding.status='circuit_open' OR c.indexing.enrichment.status='circuit_open')",
        [{"name": "@rid", "value": rid}],
    )
    cb_count = cb[0] if cb else 0
    indexed = q("SELECT VALUE COUNT(1) FROM c WHERE c.run_id=@rid AND c.type='url_status' AND c.current_status='indexed'", [{"name": "@rid", "value": rid}])
    failed = q("SELECT VALUE COUNT(1) FROM c WHERE c.run_id=@rid AND c.type='url_status' AND c.current_status='failed'", [{"name": "@rid", "value": rid}])
    skipped = q("SELECT VALUE COUNT(1) FROM c WHERE c.run_id=@rid AND c.type='url_status' AND c.current_status='skipped'", [{"name": "@rid", "value": rid}])
    total = q("SELECT VALUE COUNT(1) FROM c WHERE c.run_id=@rid AND c.type='url_status'", [{"name": "@rid", "value": rid}])

    print(
        f"[poll {poll}] run={rid[:8]} status={r.get('status')} "
        f"url_status={total[0] if total else 0} "
        f"indexed={indexed[0] if indexed else 0} failed={failed[0] if failed else 0} "
        f"skipped={skipped[0] if skipped else 0} circuit_open={cb_count} "
        f"summary[indexed/failed/chunks]={r.get('urls_indexed')}/{r.get('urls_index_failed')}/{r.get('total_chunks')}"
    )
    if r.get("status") == "completed" and total and total[0] >= 200 and (indexed[0] + failed[0] + skipped[0]) == total[0]:
        snap = (r.get("urls_indexed"), r.get("urls_index_failed"), r.get("total_chunks"), indexed[0])
        if snap == last_snapshot:
            stable += 1
        else:
            stable = 0
        last_snapshot = snap
        if stable >= 2:
            print(f"\nFINAL: {r}")
            if cb_count:
                sample = q(
                    "SELECT TOP 5 c.url, c.indexing.embedding.status AS embed_status, "
                    "c.indexing.enrichment.status AS enrich_status, c.indexing.error AS err "
                    "FROM c WHERE c.run_id=@rid AND c.type='url_status' AND "
                    "(c.indexing.embedding.status='circuit_open' OR c.indexing.enrichment.status='circuit_open')",
                    [{"name": "@rid", "value": rid}],
                )
                for s in sample:
                    print(s)
            break
    time.sleep(INTERVAL)
