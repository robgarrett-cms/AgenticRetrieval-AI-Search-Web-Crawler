from azure.cosmos import CosmosClient
from azure.identity import DefaultAzureCredential

c = CosmosClient("https://cosmos-webcrawler-0qs1.documents.azure.com:443/", credential=DefaultAzureCredential())
cont = c.get_database_client("pipeline-logs").get_container_client("ingestion-logs")
rid = "501d9ca5-9486-4b2b-aec5-3f5be2b65dd0"
q = (
    "SELECT c.url, c.indexing.error AS err, c.indexing.embedding.status AS embed, "
    "c.indexing.enrichment.status AS enrich, c.indexing.chunking.status AS chunk, "
    "c.indexing.chunk_count AS chunks "
    "FROM c WHERE c.run_id=@rid AND c.current_status='failed'"
)
for d in cont.query_items(query=q, parameters=[{"name": "@rid", "value": rid}], partition_key=rid):
    print(d)
