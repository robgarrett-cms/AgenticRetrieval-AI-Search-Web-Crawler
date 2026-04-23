import './ChatWidget.css';
import { useState, useEffect, useRef, useCallback } from 'react';

// ---- CDN loader for botframework-webchat and markdown-it ----
// This avoids npm import issues with bundlers like Gatsby/Webpack.
const CDN_SCRIPTS = [
  { src: 'https://cdn.botframework.com/botframework-webchat/latest/webchat.js', global: 'WebChat' },
  { src: 'https://cdn.jsdelivr.net/npm/markdown-it@14/dist/markdown-it.min.js', global: 'markdownit' },
];

let _cdnReady = null;
function loadCdnScripts() {
  if (_cdnReady) return _cdnReady;
  _cdnReady = Promise.all(
    CDN_SCRIPTS.map(({ src, global: g }) => {
      if (window[g]) return Promise.resolve();
      return new Promise((resolve, reject) => {
        const s = document.createElement('script');
        s.src = src;
        s.async = true;
        s.onload = resolve;
        s.onerror = () => reject(new Error(`Failed to load ${src}`));
        document.head.appendChild(s);
      });
    })
  );
  return _cdnReady;
}

let md = null;
function getMd() {
  if (!md) md = window.markdownit({ html: true, linkify: true, breaks: true });
  return md;
}

// ---- Configuration ----
const TOKEN_ENDPOINT = import.meta.env.VITE_TOKEN_ENDPOINT || '';
const DIRECT_LINE_SECRET = import.meta.env.VITE_DIRECT_LINE_SECRET || '';
const DIRECT_LINE_DOMAIN =
  import.meta.env.VITE_DIRECT_LINE_DOMAIN ||
  'https://directline.botframework.com/v3/directline';

const DEFAULT_WIDTH = 420;
const DEFAULT_HEIGHT = 600;
const MIN_WIDTH = 320;
const MIN_HEIGHT = 400;
const MAX_WIDTH = 800;

// Web Chat style options — matches customer branding
const styleOptions = {
  accent: '#0d2499',
  backgroundColor: '#f2f2f2',

  bubbleBackground: '#fff',
  bubbleTextColor: '#323a45',
  bubbleBorderColor: '#d6d7d9',
  bubbleBorderRadius: 18,
  bubbleBorderWidth: 1,
  bubbleNubSize: 0,

  bubbleFromUserBackground: 'linear-gradient(135deg, #0d2499, #09196b)',
  bubbleFromUserTextColor: '#fff',
  bubbleFromUserBorderRadius: 18,
  bubbleFromUserNubSize: 0,

  sendBoxBackground: '#fff',
  sendBoxTextColor: '#212121',
  sendBoxButtonColor: '#0d2499',
  sendBoxButtonColorOnHover: '#09196b',
  sendBoxPlaceholderColor: '#aeb0b5',

  primaryFont: "'Public Sans', 'Inter', 'Roboto', 'Helvetica Neue', 'Arial Nova', 'Nimbus Sans', 'Arial', sans-serif",
  fontSizeSmall: '13px',

  suggestedActionBackground: '#e7e9f5',
  suggestedActionBorderColor: '#0d2499',
  suggestedActionTextColor: '#0d2499',

  botAvatarInitials: 'CMS',
  userAvatarInitials: 'You',
  botAvatarBackgroundColor: '#0d2499',

  hideUploadButton: true,
  rootHeight: '100%',
  rootWidth: '100%',
};

// ---- Custom Markdown renderer (collapsible related links) ----
function renderMarkdown(text) {
  console.log('[renderMarkdown] called with:', JSON.stringify(text));

  // Split at the "Related Links" boundary before rendering markdown.
  // Formats: ...\n\n### Related Links (2)\n  OR  ...\n\n---\n\n### Related Links\n
  const relatedPattern = /\n(?:---\s*\n+)?\s*#{0,6}\s*((?:Related\s+Links?|Sources?|References?|Citations?|Learn\s+More)(?:\s*\(\d+\))?)\s*:?\s*\n/i;
  const splitMatch = text.match(relatedPattern);
  console.log('[renderMarkdown] pattern match:', splitMatch);

  if (splitMatch) {
    const idx = splitMatch.index;
    let label = splitMatch[1];
    let mainText = text.slice(0, idx);
    const linksText = text.slice(idx + splitMatch[0].length);

    // Build URL map from "Link N: url" or "Link N: [url](url)" entries
    const urlMap = {};
    const linkEntries = linksText.matchAll(/Link\s+(\d+)\s*:\s*(?:\[.*?\]\()?(https?:\/\/[^\s)]+)/g);
    for (const m of linkEntries) {
      urlMap[m[1]] = m[2];
    }

    // Replace inline citation references with superscript links
    // Handles: [1], [^1^], [^1_1^], [^1_2^] etc.
    mainText = mainText.replace(/\[\^?(\d+)(?:[_]\d+)?\^?\]/g, (match, num) => {
      const url = urlMap[num];
      if (url) {
        return `<a href="${url}" target="_blank" rel="noopener noreferrer" class="c-bedrock-widget__cite-ref" title="${url}">[${num}]</a>`;
      }
      return `<sup>[${num}]</sup>`;
    });

    // Append link count if not already present
    if (!/\(\d+\)/.test(label)) {
      const linkCount = (linksText.match(/^Link\s+\d+/gm) || []).length
        || (linksText.match(/^-\s/gm) || []).length
        || (linksText.match(/https?:\/\//g) || []).length;
      if (linkCount > 0) label += ` (${linkCount})`;
    }
    const mainHtml = getMd().render(mainText);
    const linksHtml = getMd().render(linksText);
    return `${mainHtml}<details class="c-bedrock-widget__citations"><summary>${label}</summary><div class="c-bedrock-widget__citations-body">${linksHtml}</div></details>`;
  }

  return getMd().render(text);
}

// ---- Helpers ----
function loadSession(key, fallback) {
  if (typeof window === 'undefined') return fallback;
  try {
    const v = sessionStorage.getItem(key);
    return v ? JSON.parse(v) : fallback;
  } catch {
    return fallback;
  }
}
function saveSession(key, value) {
  if (typeof window !== 'undefined')
    sessionStorage.setItem(key, JSON.stringify(value));
}

// Render Web Chat into a DOM node using the CDN's renderWebChat(),
// avoiding dual-React conflicts with the host app.
function WebChatRenderer({ directLine, styleOptions, renderMarkdown }) {
  const containerRef = useRef(null);

  useEffect(() => {
    if (!containerRef.current || !window.WebChat) return;
    window.WebChat.renderWebChat(
      { directLine, styleOptions, renderMarkdown },
      containerRef.current
    );
  }, [directLine, styleOptions, renderMarkdown]);

  return <div ref={containerRef} style={{ height: '100%' }} />;
}

export default function ChatWidget() {
  // ---- Widget open/close ----
  const [isOpen, setIsOpen] = useState(() =>
    typeof window !== 'undefined' &&
    sessionStorage.getItem('bedrockWidgetOpen') === 'true'
  );

  // ---- Position & size (session-persisted, matches existing widget keys) ----
  const [position, setPosition] = useState(() =>
    loadSession('bedrockWidgetPosition', {
      x: 24,
      y: typeof window !== 'undefined' ? window.innerHeight - 690 : 100,
    })
  );
  const [size, setSize] = useState(() =>
    loadSession('bedrockWidgetSize', {
      width: DEFAULT_WIDTH,
      height: DEFAULT_HEIGHT,
    })
  );
  const preferredPos = useRef(
    loadSession('bedrockWidgetPreferredPosition', null) || position
  );

  // ---- Drag state ----
  const [isDragging, setIsDragging] = useState(false);
  const [dragStart, setDragStart] = useState({ x: 0, y: 0 });

  // ---- Resize state ----
  const [isResizing, setIsResizing] = useState(false);
  const [resizeStart, setResizeStart] = useState({
    x: 0, y: 0, width: 0, height: 0,
  });

  // ---- Direct Line ----
  const [directLine, setDirectLine] = useState(null);
  const [error, setError] = useState(null);

  const containerRef = useRef(null);

  // ---- Toggle open/close ----
  const toggle = useCallback(() => {
    const next = !isOpen;
    setIsOpen(next);
    saveSession('bedrockWidgetOpen', next);
  }, [isOpen]);

  // ---- Escape to close ----
  useEffect(() => {
    const onKey = (e) => {
      if (e.key === 'Escape' && isOpen) {
        setIsOpen(false);
        saveSession('bedrockWidgetOpen', false);
      }
    };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [isOpen]);

  // ---- Persist position & size ----
  useEffect(() => saveSession('bedrockWidgetPosition', position), [position]);
  useEffect(() => saveSession('bedrockWidgetSize', size), [size]);

  // ---- Keep widget in viewport on resize ----
  useEffect(() => {
    if (typeof window === 'undefined') return;
    const onResize = () => {
      const vw = window.innerWidth;
      const vh = window.innerHeight;
      let { width, height } = size;
      let changed = false;
      if (width > vw - 20) { width = Math.max(MIN_WIDTH, vw - 20); changed = true; }
      if (height > vh - 20) { height = Math.max(MIN_HEIGHT, vh - 20); changed = true; }
      if (changed) setSize({ width, height });

      const ref = preferredPos.current;
      const x = Math.max(0, Math.min(ref.x, vw - width));
      const y = Math.max(0, Math.min(ref.y, vh - height));
      setPosition((prev) =>
        x !== prev.x || y !== prev.y ? { x, y } : prev
      );
    };
    window.addEventListener('resize', onResize);
    return () => window.removeEventListener('resize', onResize);
  }, [size]);

  // ---- Drag ----
  useEffect(() => {
    if (!isDragging) return;
    const onMove = (e) => {
      const dx = e.clientX - dragStart.x;
      const dy = e.clientY - dragStart.y;
      setPosition((prev) => ({
        x: Math.max(0, Math.min(window.innerWidth - size.width, prev.x + dx)),
        y: Math.max(0, Math.min(window.innerHeight - size.height, prev.y + dy)),
      }));
      setDragStart({ x: e.clientX, y: e.clientY });
    };
    const onUp = () => {
      setIsDragging(false);
      setPosition((prev) => {
        preferredPos.current = prev;
        saveSession('bedrockWidgetPreferredPosition', prev);
        return prev;
      });
    };
    document.addEventListener('mousemove', onMove);
    document.addEventListener('mouseup', onUp);
    return () => {
      document.removeEventListener('mousemove', onMove);
      document.removeEventListener('mouseup', onUp);
    };
  }, [isDragging, dragStart, size]);

  // ---- Resize ----
  useEffect(() => {
    if (!isResizing) return;
    const onMove = (e) => {
      const dx = e.clientX - resizeStart.x;
      const dy = e.clientY - resizeStart.y;
      setSize({
        width: Math.max(MIN_WIDTH, Math.min(MAX_WIDTH, resizeStart.width + dx)),
        height: Math.max(
          MIN_HEIGHT,
          Math.min(window.innerHeight - 100, resizeStart.height + dy)
        ),
      });
    };
    const onUp = () => setIsResizing(false);
    document.addEventListener('mousemove', onMove);
    document.addEventListener('mouseup', onUp);
    return () => {
      document.removeEventListener('mousemove', onMove);
      document.removeEventListener('mouseup', onUp);
    };
  }, [isResizing, resizeStart]);

  // ---- Direct Line connection ----
  const [cdnLoaded, setCdnLoaded] = useState(!!window.WebChat);

  useEffect(() => {
    if (!isOpen) return;
    loadCdnScripts().then(() => setCdnLoaded(true)).catch((err) => {
      console.error('CDN load error:', err);
      setError(err.message);
    });
  }, [isOpen]);

  useEffect(() => {
    if (!isOpen || !cdnLoaded || directLine) return;

    async function connect() {
      try {
        let token;
        let conversationId;

        // Check for an existing session to reconnect to
        const saved = loadSession('bedrockWidgetDLSession', null);
        if (saved && saved.token && saved.conversationId) {
          // Try to refresh the existing token to continue the conversation
          try {
            const res = await fetch(
              `${DIRECT_LINE_DOMAIN}/tokens/refresh`,
              {
                method: 'POST',
                headers: {
                  Authorization: `Bearer ${saved.token}`,
                  'Content-Type': 'application/json',
                },
              }
            );
            if (res.ok) {
              const data = await res.json();
              token = data.token;
              conversationId = saved.conversationId;
              // Update the stored token with the refreshed one
              saveSession('bedrockWidgetDLSession', {
                token,
                conversationId,
              });
            }
          } catch {
            // Refresh failed — fall through to create a new conversation
          }
        }

        // No existing session or refresh failed — get a fresh token
        if (!token) {
          // Clear any stale session data
          if (typeof window !== 'undefined')
            sessionStorage.removeItem('bedrockWidgetDLSession');
          conversationId = null;

          if (TOKEN_ENDPOINT) {
            const res = await fetch(TOKEN_ENDPOINT, { method: 'POST' });
            if (!res.ok)
              throw new Error(`Token endpoint returned ${res.status}`);
            token = (await res.json()).token;
          } else if (DIRECT_LINE_SECRET) {
            const res = await fetch(
              `${DIRECT_LINE_DOMAIN}/tokens/generate`,
              {
                method: 'POST',
                headers: {
                  Authorization: `Bearer ${DIRECT_LINE_SECRET}`,
                  'Content-Type': 'application/json',
                },
              }
            );
            if (!res.ok)
              throw new Error(`Token generation failed: ${res.status}`);
            token = (await res.json()).token;
          } else {
            throw new Error(
              'Set VITE_TOKEN_ENDPOINT or VITE_DIRECT_LINE_SECRET in .env.local'
            );
          }
        }

        const dlOptions = { domain: DIRECT_LINE_DOMAIN, token };
        if (conversationId) {
          dlOptions.conversationId = conversationId;
        }
        const dl = window.WebChat.createDirectLine(dlOptions);

        // Only send startConversation for brand-new conversations
        if (!conversationId) {
          dl.postActivity({
            type: 'event',
            name: 'startConversation',
            from: { id: 'user', name: 'User' },
          }).subscribe();
        }

        // Capture conversationId once the connection is established
        const sub = dl.activity$.subscribe((activity) => {
          if (activity.conversation && activity.conversation.id) {
            saveSession('bedrockWidgetDLSession', {
              token,
              conversationId: activity.conversation.id,
            });
            sub.unsubscribe();
          }
        });

        setDirectLine(dl);
      } catch (err) {
        console.error('Direct Line connection error:', err);
        setError(err.message);
      }
    }
    connect();
  }, [isOpen, cdnLoaded, directLine]);

  // ---- Header drag start (ignore clicks on action buttons) ----
  const onHeaderMouseDown = (e) => {
    if (e.target.closest('.c-bedrock-widget__header-actions')) return;
    setIsDragging(true);
    setDragStart({ x: e.clientX, y: e.clientY });
  };

  // ---- Resize handle ----
  const onResizeMouseDown = (e) => {
    e.stopPropagation();
    setIsResizing(true);
    setResizeStart({
      x: e.clientX,
      y: e.clientY,
      width: size.width,
      height: size.height,
    });
  };

  // ---- New conversation ----
  const onRefresh = () => {
    // Clear the saved session so a new conversation starts
    if (typeof window !== 'undefined')
      sessionStorage.removeItem('bedrockWidgetDLSession');
    setDirectLine(null);
    setError(null);
  };

  return (
    <>
      {/* Launcher — bottom-left, matches existing widget */}
      <button
        className="c-bedrock-widget__launcher"
        onClick={toggle}
        aria-label="Open CMS Assistant"
      >
        💬
      </button>

      {/* Widget container — absolutely positioned, draggable, resizable */}
      {isOpen && (
        <div
          ref={containerRef}
          className={
            'c-bedrock-widget__container' +
            (isDragging ? ' is-dragging' : '') +
            (isResizing ? ' is-resizing' : '')
          }
          style={{
            left: position.x + 'px',
            top: position.y + 'px',
            width: size.width + 'px',
            height: size.height + 'px',
          }}
        >
          {/* Header */}
          <div
            className="c-bedrock-widget__header"
            onMouseDown={onHeaderMouseDown}
          >
            <div className="c-bedrock-widget__header-content">
              <div className="c-bedrock-widget__header-title">
                CMS Assistant
              </div>
              <div className="c-bedrock-widget__header-subtitle">
                Ask me about CMS Hybrid Cloud
              </div>
            </div>
            <div className="c-bedrock-widget__header-actions">
              <button
                className="c-bedrock-widget__refresh"
                onClick={onRefresh}
                aria-label="Start new conversation"
              >
                ↻
              </button>
              <button
                className="c-bedrock-widget__close"
                onClick={toggle}
                aria-label="Close CMS Assistant"
              >
                ×
              </button>
            </div>
          </div>

          {/* Messages / Web Chat */}
          <div className="c-bedrock-widget__messages">
            {error ? (
              <div className="c-bedrock-widget__error">
                <p><strong>Connection Error</strong></p>
                <p>{error}</p>
              </div>
            ) : directLine && cdnLoaded ? (
              <WebChatRenderer
                directLine={directLine}
                styleOptions={styleOptions}
                renderMarkdown={renderMarkdown}
              />
            ) : (
              <div className="c-bedrock-widget__loading">
                <span>●</span>
                <span>●</span>
                <span>●</span>
              </div>
            )}
          </div>

          {/* Resize handle */}
          <div
            className="c-bedrock-widget__resize-handle"
            onMouseDown={onResizeMouseDown}
            aria-label="Resize widget"
          />
        </div>
      )}
    </>
  );
}
