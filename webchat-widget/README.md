# CMS Assistant — Web Chat Widget

Drop-in React component that replaces the existing Bedrock chat widget with a Copilot Studio agent powered by the [Bot Framework Web Chat SDK](https://github.com/microsoft/BotFramework-WebChat).

The component matches the existing widget pixel-for-pixel — same BEM class names (`c-bedrock-widget__*`), same drag/resize/session behavior, same `sessionStorage` keys — so your existing CSS continues to work without changes.

---

## Repository Structure

```
cms-agent-webchat/
├── src/
│   ├── main.jsx                     # Vite entry point
│   ├── App.jsx                      # Root component (Portal + ChatWidget)
│   ├── components/
│   │   ├── ChatWidget.jsx           # ⭐ The widget component (drop-in replacement)
│   │   ├── ChatWidget.css           # Widget styles (extracted from cloud.cms.gov)
│   │   └── Portal.jsx               # Mock portal page (demo only)
│   └── styles/
│       └── global.css               # Mock page styles (demo only)
├── api/
│   ├── host.json                    # Azure Functions host config
│   ├── local.settings.json          # Local dev settings (DO NOT commit)
│   └── token/
│       ├── function.json            # HTTP trigger binding
│       └── index.js                 # ⭐ Token endpoint (exchanges secret for token)
├── .env.example                     # Environment variable template
├── index.html                       # Vite HTML template
├── package.json
└── vite.config.js
```

**Files you need:**
- `src/components/ChatWidget.jsx` — the widget component
- `src/components/ChatWidget.css` — the widget styles
- `api/token/` — the server-side token endpoint

**Files for demo only (not needed in your Gatsby site):**
- `src/components/Portal.jsx`, `src/styles/global.css`, `src/App.jsx`, `src/main.jsx`

---

## Prerequisites

1. **Copilot Studio agent** with Direct Line channel enabled
2. **Direct Line secret** from Copilot Studio → Settings → Channels → Direct Line
3. **Node.js 18+**

---

## Quick Start (Standalone Demo)

```bash
# Clone and install
git clone <repo-url>
cd cms-agent-webchat
npm install

# Configure
cp .env.example .env.local
# Edit .env.local — set VITE_DIRECT_LINE_SECRET to your Direct Line secret

# Run
npm run dev
# Open http://localhost:5173
```

---

## Integration into Your Gatsby Site

### Step 1 — Install the dependency

```bash
npm install botframework-webchat
```

### Step 2 — Copy the component files

Copy into the Gatsby project:
- `ChatWidget.jsx` → `src/components/ChatWidget.jsx`
- `ChatWidget.css` → `src/components/ChatWidget.css`

### Step 3 — Update environment variables

The component reads three `VITE_*` env vars. In Gatsby, these should use the `GATSBY_` prefix instead. Update the top of `ChatWidget.jsx`:

```js
// Change these three lines:
const TOKEN_ENDPOINT = import.meta.env.VITE_TOKEN_ENDPOINT || '';
const DIRECT_LINE_SECRET = import.meta.env.VITE_DIRECT_LINE_SECRET || '';
const DIRECT_LINE_DOMAIN = import.meta.env.VITE_DIRECT_LINE_DOMAIN || '...';

// To:
const TOKEN_ENDPOINT = process.env.GATSBY_TOKEN_ENDPOINT || '';
const DIRECT_LINE_SECRET = process.env.GATSBY_DIRECT_LINE_SECRET || '';
const DIRECT_LINE_DOMAIN = process.env.GATSBY_DIRECT_LINE_DOMAIN || '...';
```

Then add to the Gatsby site's `.env.production`:

```
GATSBY_TOKEN_ENDPOINT=https://<your-function-app>.azurewebsites.us/api/token
GATSBY_DIRECT_LINE_DOMAIN=https://directline.botframework.us/v3/directline
```

### Step 4 — Replace the Bedrock widget in the layout

In the Gatsby layout component (the file that contains `<BedrockWidget />`), swap the import:

```jsx
// Remove:
import BedrockWidget from './BedrockWidget';

// Add:
import ChatWidget from './ChatWidget';

// In the JSX, replace <BedrockWidget /> with:
<ChatWidget />
```

The widget uses the same `c-bedrock-widget__*` CSS class names and `sessionStorage` keys as the existing Bedrock widget, so everything else (position, size, open state) carries over seamlessly.

### Step 5 — Deploy the token endpoint

The `api/token/` Azure Function exchanges the Direct Line secret for a short-lived token so the secret never reaches the browser.

**Option A — Azure Static Web Apps** (recommended):
The `api/` folder is auto-detected as managed Functions. Just deploy the whole project.

**Option B — Standalone Azure Functions:**

```bash
cd api
func azure functionapp publish <your-function-app-name>
```

Then set the app setting in the Azure portal:
- `DIRECT_LINE_SECRET` = your Direct Line secret
- `DIRECT_LINE_DOMAIN` = `https://directline.botframework.us/v3/directline`

---

## How It Works

| Feature | Details |
|---------|---------|
| **Chat engine** | Bot Framework Web Chat SDK v4 via Direct Line |
| **Connection** | Token-based (secret stays server-side) |
| **Session persistence** | Saves `token` + `conversationId` to `sessionStorage`; reconnects on page navigation so conversation history is preserved |
| **Drag & resize** | Matches existing widget — header to drag, corner handle to resize |
| **Position/size memory** | Persisted in `sessionStorage` (same keys as Bedrock widget) |
| **Escape to close** | Yes |
| **New conversation** | ↻ button clears session and starts fresh |
| **GCC support** | Set `DIRECT_LINE_DOMAIN` to the GCC endpoint |

---

## Environment Variables

| Variable | Required | Description |
|----------|----------|-------------|
| `VITE_TOKEN_ENDPOINT` | Prod | URL of the token Azure Function (`/api/token`) |
| `VITE_DIRECT_LINE_SECRET` | Dev only | Direct Line secret (for local testing without the Function) |
| `VITE_DIRECT_LINE_DOMAIN` | Yes | Direct Line endpoint. Defaults to commercial. Use `https://directline.botframework.us/v3/directline` for GCC |

---

## Enabling Direct Line in Copilot Studio

1. Open [Copilot Studio](https://copilotstudio.microsoft.com)
2. Select your agent → **Settings** → **Channels**
3. Click **Direct Line**
4. Copy the **Secret** — this goes into the Azure Function's `DIRECT_LINE_SECRET` app setting
5. Save

---

## Security Notes

- The Direct Line **secret** must never be exposed to the browser. Always use the token endpoint in production.
- The token endpoint (`api/token/`) is set to `anonymous` auth level. If the site is public-facing, consider adding authentication or rate limiting.
- Direct Line tokens expire after ~30 minutes. The widget auto-refreshes tokens on reconnect.

- [@vitejs/plugin-react](https://github.com/vitejs/vite-plugin-react/blob/main/packages/plugin-react) uses [Oxc](https://oxc.rs)
- [@vitejs/plugin-react-swc](https://github.com/vitejs/vite-plugin-react/blob/main/packages/plugin-react-swc) uses [SWC](https://swc.rs/)

## React Compiler

The React Compiler is not enabled on this template because of its impact on dev & build performances. To add it, see [this documentation](https://react.dev/learn/react-compiler/installation).

## Expanding the ESLint configuration

If you are developing a production application, we recommend using TypeScript with type-aware lint rules enabled. Check out the [TS template](https://github.com/vitejs/vite/tree/main/packages/create-vite/template-react-ts) for information on how to integrate TypeScript and [`typescript-eslint`](https://typescript-eslint.io) in your project.
