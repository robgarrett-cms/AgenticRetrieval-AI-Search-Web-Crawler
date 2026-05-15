from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential

c = CosmosClient("https://cosmos-webcrawler-0qs1.documents.azure.com:443/", credential=DefaultAzureCredential())
cont = c.get_database_client("pipeline-logs").get_container_client("ingestion-logs")

runs = list(cont.query_items(
    query="SELECT TOP 6 c.run_id, c.status, c.urls_enqueued, c.urls_indexed, c.urls_index_failed, c.total_chunks, c.search_doc_count, c.completed_at FROM c WHERE c.type='run_summary' ORDER BY c._ts DESC",
    enable_cross_partition_query=True,
))

for r in runs:
    rid = r["run_id"]
    groups = list(cont.query_items(
        query="SELECT c.current_status AS s, COUNT(1) AS n FROM c WHERE c.type='url_status' AND c.run_id=@rid GROUP BY c.current_status",
        parameters=[{"name": "@rid", "value": rid}],
        partition_key=rid,
    ))
    cb = list(cont.query_items(
        query="SELECT VALUE COUNT(1) FROM c WHERE c.type='url_status' AND c.run_id=@rid AND (c.indexing.embedding.status='circuit_open' OR c.indexing.enrichment.status='circuit_open')",
        parameters=[{"name": "@rid", "value": rid}],
        partition_key=rid,
    ))
    print(
        f"{rid[:8]} enq={r.get('urls_enqueued')} "
        f"summary[idx/fail/chunks]={r.get('urls_indexed')}/{r.get('urls_index_failed')}/{r.get('total_chunks')} "
        f"search_docs={r.get('search_doc_count')} "
        f"per_url={ {g['s']: g['n'] for g in groups} } "
        f"circuit_open={cb[0] if cb else 0}"
    )
