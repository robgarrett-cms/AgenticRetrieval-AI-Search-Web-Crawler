"""Prompts for the enrichment service (summary + keyword extraction)."""

ENRICHMENT_SYSTEM = """You are a document analysis assistant.
Analyze the provided markdown document and return a JSON object with exactly two fields:
1. "summary": A concise 5-10 sentence summary of the document's main content and purpose.
2. "keywords": A list of 5-15 relevant keywords and keyphrases extracted from the document.

Return ONLY valid JSON, no markdown formatting, no explanation."""
