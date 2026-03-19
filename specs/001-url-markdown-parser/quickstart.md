# Quickstart: URL-to-Markdown Parser

**Feature**: 001-url-markdown-parser  
**Date**: 2026-03-18

## Prerequisites

- Python 3.11
- [Azure Functions Core Tools v4](https://learn.microsoft.com/en-us/azure/azure-functions/functions-run-local)
- [Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli) (for Managed Identity auth locally)
- VS Code with [Azure Functions extension](https://marketplace.visualstudio.com/items?itemName=ms-azuretools.vscode-azurefunctions)
- An Azure Storage Account with two containers:
  - `url-input` — input container (drop `.txt` files here)
  - `markdown-output` — output container (converted `.md` files land here)

## Setup

```bash
# Clone and enter the project
git clone <repo-url>
cd AgenticRetrieval-AI-Search-Web-Crawler
git checkout 001-url-markdown-parser

# Create virtual environment
python -m venv .venv
.venv\Scripts\activate      # Windows
# source .venv/bin/activate  # macOS/Linux

# Install dependencies
pip install -r requirements.txt
```

## Configure Local Settings

Copy `local.settings.sample.json` to `local.settings.json` and fill in:

```json
{
  "IsEncrypted": false,
  "Values": {
    "AzureWebJobsStorage": "UseDevelopmentStorage=true",
    "FUNCTIONS_WORKER_RUNTIME": "python",
    "STORAGE_ACCOUNT_NAME": "<your-storage-account-name>",
    "INPUT_CONTAINER_NAME": "url-input",
    "OUTPUT_CONTAINER_NAME": "markdown-output",
    "URL_FETCH_TIMEOUT_SECONDS": "30",
    "MAX_CONTENT_SIZE_BYTES": "5242880",
    "USER_AGENT": "AgenticRetrieval-WebCrawler/1.0"
  }
}
```

## Run Locally (F5 Debugging)

1. Open the project in VS Code
2. Press **F5** (or Run → Start Debugging)
3. VS Code will start `func host start` with the Python debugger attached
4. Set breakpoints in `function_app.py` or any file in `services/`
5. Upload a `.txt` file to `url-input` container to trigger the function

## Run from Terminal

```bash
func host start
```

## Test

```bash
# Run all tests
pytest tests/ -v

# Run a specific test file
pytest tests/test_url_parser.py -v
```

## Example Input File

Create a file named `urls.txt`:

```text
https://example.com
https://docs.python.org/3/library/functions.html
https://httpx.readthedocs.io/en/latest/
```

Upload it to the `url-input` container. The function will produce three `.md` files in `markdown-output`.
