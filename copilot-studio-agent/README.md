# Copilot Studio Agent

This folder contains the Copilot Studio agent as a Power Platform solution package.

## Prerequisites

- Access to a **GCC Power Platform environment**
- The Azure Function app deployed with the search endpoint (`/api/search`) and its function key

## Installation

1. Download the latest `CCGChatbot_1_0_0_X.zip` file from this folder in the GitHub repo.

2. Navigate to [Power Apps (GCC)](https://make.gov.powerapps.us) and sign in.

3. Select the target environment from the environment picker (top-right).

4. Go to **Solutions** in the left navigation.

5. Click **Import solution** → **Browse** and select the downloaded `.zip` file.

6. Click **Next**. You will be prompted to provide values for two environment variables:

   | Variable | Description |
   |----------|-------------|
   | `queryFunctionKey` | The function key for authenticating calls to the Azure Function |
   | `queryURL` | The endpoint URL for the search function (e.g., `https://<your-function-app>.azurewebsites.us/api/search`) |

7. Enter the values and click **Import**.

8. Once the import completes, the agent will be available in [Copilot Studio (GCC)](https://copilotstudio.gov.microsoft.us) under the selected environment.

## Finding the Environment Variable Values

- **queryURL** — The full URL of your deployed Azure Function search endpoint (e.g., `https://<your-function-app>.azurewebsites.us/api/search`).
- **queryFunctionKey** — Found in the Azure Portal under your Function App → **Functions** → **SearchQuery** → **Function Keys**.
