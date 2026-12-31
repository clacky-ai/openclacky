// ── Sessions — session state, rendering, message cache ────────────────────
//
// Responsibilities:
//   - Maintain the canonical sessions list
//   - session_list (WS) is used ONLY on initial connect to populate the list
//   - After that, the list is maintained locally:
//       add: from POST /api/sessions response
//       update: from session_update WS event
//       remove: from session_deleted WS event
//   - Render the session sidebar list
//   - Manage per-session message DOM cache (fast panel switch)
//   - Select / deselect sessions — panel switching is delegated to Router
//   - Load message history via GET /api/sessions/:id/messages (cursor pagination)
//
// Depends on: WS (ws.js), Router (app.js), global $ / escapeHtml helpers
// ─────────────────────────────────────────────────────────────────────────

const Sessions = (() => {
  const _sessions          = [];  // [{ id, name, status, total_tasks, total_cost }]
  const _historyState      = {};  // Per-session history window, cursors and in-flight request.
  const _renderedCreatedAt = {};  // { [session_id]: Set<number> } — dedup by created_at
  const _pendingWebBubbles = {};  // { [session_id]: Element[] } — optimistic user wraps awaiting created_at stamp
  const _DRAFT_PREFIX      = "clacky-composer-draft:";
  const _drafts            = new Map();  // { [session_id]: composer text }, mirrored to per-session localStorage keys
  const _attachmentDrafts  = new Map();  // { [session_id]: { images: [...], files: [...] } }
  const _quoteDrafts       = new Map();  // { [session_id]: staged quote cards (quote-select.js) }
  let   _activeId          = null;
  let   _modelTipOffered   = false;   // the info-bar model hint is offered once per page load
  let   _hasMore           = false;   // unified pagination: are there older sessions to load?
  let   _loadingMore       = false;
  // Search state
  const _filter            = { q: "", date: "", type: "" };  // committed filter (applied to the search overlay)
  let   _searchTypeSelect  = null;
  let   _searchOpen        = false;   // is the command-palette search overlay visible?
  // Search results live in their own list, rendered into the overlay's
  // #session-search-results — they NEVER replace the sidebar session list.
  let   _searchResults     = [];
  // Sessions resolved by id but not in the paged sidebar list — e.g. landed
  // here via search-result click, URL deep link, share link, browser
  // back/forward, or external notification jump. Acts as a local cache for
  // `findOrFetch`. Excluded from sidebar render and from the loadMore cursor
  // so the pagination of `_sessions` stays correct.
  const _extraSessions     = [];
  // Unknown session_update rows can affect folded-group counts before their
  // corresponding creation update arrives. Track those adjustments separately
  // so promoting a cached row into `_sessions` stays idempotent.
  const _countedExtraIds   = new Set();
  // Sessions that finished while the user was looking elsewhere. Holds a
  // transient "done" dot until the session is opened or DONE_DOT_TTL elapses,
  // so a completed background task is noticeable without a permanent marker.
  const _recentlyDone      = new Map();  // { [session_id]: { timer, summary } }
  const DONE_DOT_TTL       = 5 * 60 * 1000;
  // Summary taken from _recentlyDone on open, appended once that history loads.
  let   _unseenSummary     = null;  // { id, ev } | null
  // Active search result split when _filter.q is non-empty:
  // { nameIds: Set<id>, contentIds: Set<id>, contentLoaded: bool }
  let   _searchSplit       = null;
  let   _searchToken       = 0;       // monotonic counter; in-flight requests check against this
  // ── Folded sidebar groups (cron / ext) ───────────────────────────────────
  // Sessions whose `source` matches a folded group are pulled out of the main
  // sidebar list and represented by a single virtual entry that opens a
  // sub-view. Each group paginates *independently* of the outer list so that
  // "Load more" inside a sub-view never advances the outer list's cursor, and
  // so all of a group's sessions can be loaded even when they're sparse across
  // the mixed outer pages. Rows fetched here are pushed into the shared
  // `_sessions` array (with dedup), so WS updates / patch / remove keep working
  // unchanged; only the cursor + hasMore/loading flags are per-group.
  //
  // Sessions assigned to a project never count toward a group — they render in
  // the project section instead.
  const GROUP_SOURCES = ["cron", "ext"];
  const _groups = new Map(GROUP_SOURCES.map(source => [source, {
    count: 0,               // total sessions in this group (server-side, unpaginated)
    latestUpdatedAt: null,  // newest activity — decides the virtual entry's sort position
    before: null,           // cursor: server-issued sort key of the last row loaded into the sub-view
    hasMore: false,
    loadingMore: false,
  }]));
  let   _groupView         = null;   // source of the group sub-view we're in, or null
  const SOURCE_BADGE_KEYS = {
    cron:    "sessions.badge.cron",
    ext:     "sessions.badge.ext",
    channel: "sessions.badge.channel",
    setup:   "sessions.badge.setup",
  };
  const GROUP_ICONS = {
    cron: `<svg class="session-group-icon" xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M8 2v3"/><path d="M16 2v3"/><rect x="3" y="3" width="18" height="18" rx="2"/><path d="M3 9h18"/><path d="m9 15 2 2 4-4"/></svg>`,
    ext: `<svg class="session-group-icon" xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M15.39 4.39a1 1 0 0 0 1.68-.474 2.5 2.5 0 1 1 3.014 3.015 1 1 0 0 0-.474 1.68l1.683 1.682a2.414 2.414 0 0 1 0 3.414L19.61 15.39a1 1 0 0 1-1.68-.474 2.5 2.5 0 1 0-3.014 3.015 1 1 0 0 1 .474 1.68l-1.683 1.682a2.414 2.414 0 0 1-3.414 0L8.61 19.61a1 1 0 0 0-1.68.474 2.5 2.5 0 1 1-3.014-3.015 1 1 0 0 0 .474-1.68l-1.683-1.682a2.414 2.414 0 0 1 0-3.414L4.39 8.61a1 1 0 0 1 1.68.474 2.5 2.5 0 1 0 3.014-3.015 1 1 0 0 1-.474-1.68l1.683-1.682a2.414 2.414 0 0 1 3.414 0z"/></svg>`,
  };

  // Group a session belongs to, or null when it renders in the main list.
  // Project-assigned sessions always render in the project section.
  const _groupOf = s => (s && !s.project_id && _groups.get(s.source)) || null;

  // Server-issued sort key of the last loaded main-list row — the loadMore cursor.
  let   _cursor            = null;

  // Merge server-reported group stats (REST/WS `groups` payload) into local state.
  function _applyGroupStats(stats) {
    if (!stats) return;
    _groups.forEach((g, source) => {
      const s = stats[source];
      if (!s) return;
      if (s.count != null) g.count = s.count;
      if (s.latest_updated_at) g.latestUpdatedAt = s.latest_updated_at;
    });
  }

  let   _pendingRunTaskId  = null;  // session_id waiting to send "run_task" after subscribe
  let   _pendingMessage    = null;  // { session_id, content } — slash command to send after subscribe
  // Buffer for tool_stdout lines that arrive before history has finished rendering.
  // This happens on session switch: WS replay fires before the HTTP history fetch completes.
  // Flushed in _fetchHistory after the fragment is appended to the DOM.
  let   _pendingStdoutLines = null; // string[] | null

  // ── Chat section collapse ──────────────────────────────────────────────────
  const _CHAT_COLLAPSE_KEY = "clacky-chat-section-collapsed";
  let   _chatCollapsed     = localStorage.getItem(_CHAT_COLLAPSE_KEY) === "1";

  // ── Markdown renderer ──────────────────────────────────────────────────
  //
  // Renders assistant message text as Markdown HTML using the marked library.
  // Thinking blocks (<think>...</think>) are extracted first, then the remaining
  // text is parsed as Markdown, and the rendered segments are reassembled.

  function _renderMarkdown(rawText) {
    if (!rawText) return "";

    const OPEN_TAG  = "<think>";
    const CLOSE_TAG = "</think>";

    // Split the raw text into alternating [text, think, text, think, ...] segments.
    // We extract <think> blocks BEFORE markdown parsing so they render verbatim,
    // not as markdown.
    const segments = [];  // { type: "text"|"think", content: string }
    let rest = rawText;

    while (rest.includes(OPEN_TAG)) {
      const openIdx  = rest.indexOf(OPEN_TAG);
      const closeIdx = rest.indexOf(CLOSE_TAG, openIdx + OPEN_TAG.length);

      // Text before <think>
      if (openIdx > 0) segments.push({ type: "text",  content: rest.slice(0, openIdx) });

      if (closeIdx === -1) {
        // Unclosed <think> — treat remainder as plain text
        segments.push({ type: "text", content: rest.slice(openIdx) });
        rest = "";
        break;
      }

      const thinkContent = rest.slice(openIdx + OPEN_TAG.length, closeIdx);
      segments.push({ type: "think", content: thinkContent });
      // Strip leading newlines immediately after </think>
      rest = rest.slice(closeIdx + CLOSE_TAG.length).replace(/^\n+/, "");
    }
    if (rest) segments.push({ type: "text", content: rest });

    // Render each segment and join
    let html = "";
    segments.forEach(seg => {
      if (seg.type === "think") {
        // Thinking content: render as markdown too (it may have code blocks etc.)
        const thinkHtml = _markedParse(seg.content);
        html += _buildThinkingBlock(thinkHtml);
      } else {
        html += _markedParse(seg.content);
      }
    });

    return html;
  }

  // Paint the accumulated streaming preview as Markdown. The final message
  // replaces this element, so no copy button or other decoration is added here.
  function _paintAssistantStream(stream) {
    stream.timer = null;
    if (!stream.el.isConnected) return;
    stream.renderedAt = Date.now();
    stream.el.dataset.raw = stream.content;
    stream.el.innerHTML = _renderMarkdown(stream.content);
    _scrollToBottomIfNeeded(RenderTarget.current());
  }

  // Hosted-platform file references (`/workspace/projects/<base64url>` or the
  // full http URL, both decoding to `cch1:file:///abs/path`) have no route in a
  // local install, so messages saved before the server-side normalizer existed
  // still 404 on click. Decode them back to file:// at render time.
  function _decodeProjectRef(ref) {
    if (typeof ref !== "string") return null;
    const m = /^(?:https?:\/\/[^/]+)?\/workspace\/projects\/([A-Za-z0-9_\-=]+)$/.exec(ref);
    if (!m) return null;
    try {
      const b64 = m[1].replace(/-/g, "+").replace(/_/g, "/");
      const padded = b64 + "=".repeat((4 - (b64.length % 4)) % 4);
      const bytes = Uint8Array.from(atob(padded), (c) => c.charCodeAt(0));
      const decoded = new TextDecoder().decode(bytes);
      if (!decoded.startsWith("cch1:file://") && !decoded.startsWith("file://")) return null;
      return decoded.replace(/^cch1:/, "");
    } catch (_) {
      return null;
    }
  }

  function _restoreProjectFileRefs(text) {
    return text.replace(/(!?\[[^\]]*\]\()([^)\s]+)(\))/g, (_m, open, ref, close) => {
      const file = _decodeProjectRef(ref);
      return file ? open + file + close : _m;
    });
  }

  // Encode file:// URLs inside raw markdown BEFORE marked parses it. The AI
  // emits raw paths (spaces / non-ASCII / % literal); marked's link tokenizer
  // treats a space as the end of the URL, so links with spaces are never
  // recognized. Re-encoding the path (decode then encode, idempotent) turns
  // spaces into %20 and a literal % into %25 so marked sees a valid URL.
  //
  // A destination ends at the first unbalanced ")", so a paired "()" inside a
  // file name (备份(旧).pdf) stays part of the path instead of ending it — the
  // same rule the server-side FileLinkNormalizer uses.
  function _encodeFileUrlsInMarkdown(text) {
    return text.replace(
      /(!?\[[^\]]*\]\()(file:\/{2,3})((?:[^()\n]|\([^()\n]*\))+)(\))/g,
      (_m, open, scheme, path, close) => {
        try { path = decodeURI(path); } catch (_) { /* keep raw if malformed */ }
        return open + scheme + encodeURI(path) + close;
      }
    );
  }

  // Normalize a file:// href for use in <a href>. The AI emits raw paths
  // (Chinese chars / spaces literal); encode them to a valid percent-encoded
  // URL. Idempotent: an already-encoded path is decoded first so it isn't
  // double-encoded. Non file:// links pass through untouched.
  function _normalizeFileHref(href) {
    if (typeof href !== "string") return href;
    href = _decodeProjectRef(href) || href;
    if (!href.startsWith("file://")) return href;
    const prefix = href.match(/^file:\/{2,3}/)[0];
    let path = href.slice(prefix.length);
    try { path = decodeURI(path); } catch (_) { /* keep raw if malformed */ }
    return prefix + encodeURI(path);
  }

  function _filePathFromHref(href) {
    if (typeof href !== "string" || !href.startsWith("file://")) return "";
    let path = href.replace(/^file:\/\//, "");
    try { path = decodeURIComponent(path); } catch (_) { /* keep raw if malformed */ }
    // file:///C:/foo → /C:/foo; strip the leading slash for Windows drive letters
    if (/^\/[A-Za-z]:/.test(path)) path = path.substring(1);
    return path;
  }

  // Run marked on a text string. Returns HTML. Falls back to escaped plain text
  // if the marked library is unavailable.
  function _markedParse(text) {
    if (!text) return "";

    // Extract math BEFORE marked so backslashes / underscores survive intact.
    const math = [];
    const PLACEHOLDER = (i) => `\u0000KTX${i}\u0000`;
    // A document wrapped in a fence often contains a fenced sample of its own:
    // ```markdown … ```html … ``` … ```. CommonMark ends a block at the first
    // bare run of the same length, so the inner closer splits the document in
    // two. Widening the outer fence keeps the whole thing one block (C-5903).
    let prepared = _extractMath(text, math, PLACEHOLDER);
    prepared = _widenNestedFences(prepared);
    prepared = _restoreProjectFileRefs(prepared);
    prepared = _encodeFileUrlsInMarkdown(prepared);

    let html;
    if (typeof marked !== "undefined") {
      // Restore KTX placeholders that ended up inside code regions back to
      // their original literal — those weren't math, just text that happened
      // to look like math (C-5635). Marked alone decides what's a code region.
      const restoreMathInCode = (s) =>
        s.replace(/\u0000KTX(\d+)\u0000/g, (_, i) => {
          const m = math[+i];
          if (m) m.disabled = true;     // suppress later KaTeX render
          return m ? m.raw : "";
        });

      const renderer = new marked.Renderer();
      renderer.link = function({ href, title, text }) {
        const normalized = _normalizeFileHref(href);
        const titleAttr = title ? ` title="${escapeHtml(title).replace(/"/g, "&quot;")}"` : "";
        const filePath = _filePathFromHref(normalized);
        const tipAttr = filePath
          ? ` data-tooltip="${escapeHtml(filePath).replace(/"/g, "&quot;")}"`
          : "";
        return `<a href="${normalized}"${titleAttr}${tipAttr} target="_blank" rel="noopener noreferrer">${text}</a>`;
      };
      // Override code block rendering: apply syntax highlighting + header with
      // language label and copy button.
      renderer.code = function({ text: code, lang }) {
        code = restoreMathInCode(code);
        const language = (lang || "").split(/\s+/)[0]; // strip extra info after lang
        // Box-drawing diagrams are re-padded to display cells and their wide
        // glyphs pinned to 2ch — hljs would split them into random tokens, so
        // they skip highlighting entirely.
        const diagram =
          typeof BoxDiagram !== "undefined" && BoxDiagram.hasFrame(code)
            ? BoxDiagram.align(code)
            : null;
        const body = diagram
          ? `<pre class="box-diagram"><code>${BoxDiagram.toHtml(diagram)}</code></pre>`
          : `<pre><code class="hljs${language ? ` language-${escapeHtml(language)}` : ""}">${_highlightCode(code, language)}</code></pre>`;
        const displayLang = language || "text";
        return (
          `<div class="code-block">` +
            `<div class="code-block-header">` +
              `<span class="code-block-lang">${escapeHtml(displayLang)}</span>` +
              `<button type="button" class="code-block-copy" aria-label="${I18n.t("chat.copy")}" title="${I18n.t("chat.copy")}">` +
                `<svg class="code-copy-icon" viewBox="0 0 16 16" width="14" height="14" aria-hidden="true">` +
                  `<path fill="currentColor" d="M10 1H4a2 2 0 0 0-2 2v8h1.5V3a.5.5 0 0 1 .5-.5h6V1zm3 3H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h7a2 2 0 0 0 2-2V6a2 2 0 0 0-2-2zm.5 10a.5.5 0 0 1-.5.5H6a.5.5 0 0 1-.5-.5V6a.5.5 0 0 1 .5-.5h7a.5.5 0 0 1 .5.5v8z"/>` +
                `</svg>` +
                `<svg class="code-copy-icon-check" viewBox="0 0 16 16" width="14" height="14" aria-hidden="true">` +
                  `<path fill="currentColor" d="M13.5 3.5 6 11 2.5 7.5 1 9l5 5 9-9z"/>` +
                `</svg>` +
              `</button>` +
            `</div>` +
            body +
          `</div>`
        );
      };
      // Inline code: same restoration, then plain <code> with HTML escaping.
      renderer.codespan = function({ text }) {
        return `<code>${escapeHtml(restoreMathInCode(text))}</code>`;
      };
      try {
        html = marked.parse(prepared, { breaks: true, gfm: true, renderer });
      } catch (_) {
        // marked may throw on malformed input (e.g. internal .at() on non-array)
        html = escapeHtml(prepared).replace(/\n/g, "<br>");
      }
    } else {
      html = escapeHtml(prepared).replace(/\n/g, "<br>");
    }

    if (math.length) {
      html = html.replace(/\u0000KTX(\d+)\u0000/g, (_, i) => {
        const m = math[+i];
        if (!m || m.disabled) return "";   // already restored by renderer
        return _renderMath(m);
      });
    }
    return html;
  }

  // Apply highlight.js to a code string. Returns highlighted HTML (already escaped
  // by hljs). Falls back to plain escaped text if hljs is unavailable.
  function _highlightCode(code, language) {
    if (typeof hljs === "undefined") return escapeHtml(code);
    if (language && hljs.getLanguage(language)) {
      try {
        return hljs.highlight(code, { language, ignoreIllegals: true }).value;
      } catch (_) { /* fall through */ }
    }
    // Auto-detect when no language specified or language not recognized
    try {
      return hljs.highlightAuto(code).value;
    } catch (_) {
      return escapeHtml(code);
    }
  }

  // Pull $$...$$, \[...\], $...$, \(...\) out of `text` and replace each with a
  // sentinel placeholder so marked won't mangle the LaTeX source. The matched
  // segments are pushed onto `out` as { body, display, raw } for later KaTeX
  // rendering or — if the placeholder ends up landing inside a code block /
  // code span — restoration to the original literal by the renderer (C-5635).
  //
  // Why no code-block detection here: we don't want a second, parallel notion
  // of "what counts as code" living next to marked's. Instead we extract math
  // unconditionally, then let marked be the single arbiter — its
  // renderer.code / renderer.codespan hooks restore any placeholder that
  // turns out to be inside a code region (see _markedParse).
  function _extractMath(text, out, placeholder) {
    // Order matters: longest/most-specific delimiters first.
    const patterns = [
      { re: /\$\$([\s\S]+?)\$\$/g,                                        display: true,  wrap: (b) => `$$${b}$$`     },
      { re: /\\\[([\s\S]+?)\\\]/g,                                          display: true,  wrap: (b) => `\\[${b}\\]`   },
      { re: /\\\(([\s\S]+?)\\\)/g,                                          display: false, wrap: (b) => `\\(${b}\\)`   },
      // Inline $...$: avoid $$, escaped \$, and prevent crossing newlines/blanks.
      { re: /(^|[^\$])\$(?!\s)([^\$\n]+?)(?<!\s)\$(?!\d)/g, display: false, hasPrefix: true, wrap: (b) => `$${b}$` },
    ];
    let result = text;
    for (const { re, display, hasPrefix, wrap } of patterns) {
      result = result.replace(re, (m, a, b) => {
        const body = hasPrefix ? b : a;
        const idx  = out.length;
        out.push({ body, display, raw: wrap(body) });
        return (hasPrefix ? a : "") + placeholder(idx);
      });
    }
    return result;
  }

  function _renderMath({ body, display }) {
    if (typeof katex === "undefined") {
      return `<code>${escapeHtml((display ? "$$" : "$") + body + (display ? "$$" : "$"))}</code>`;
    }
    try {
      return katex.renderToString(body, {
        displayMode: display,
        throwOnError: false,
        output: "html",
      });
    } catch (e) {
      return `<code class="katex-error">${escapeHtml(body)}</code>`;
    }
  }

  // CommonMark ends a fenced block at the first run of its own char that is at
  // least as long as the opener, so a document fenced with ``` whose body
  // samples its own ```html code ends at that sample's closer and the rest
  // spills onto the page as prose (C-5903). Fenced blocks do not nest — what
  // sits inside one is text — so lengthening the fence past every run it holds
  // makes the sample literal again. Only the outermost fence may grow: a longer
  // fence further in would close the outer one instead.
  const _FENCE_LINE = /^ {0,3}(`{3,}|~{3,})(.*)$/m;

  function _widenNestedFences(text) {
    if (!_FENCE_LINE.test(text)) return text;

    const lines = text.split("\n");
    const blocks = [];
    const stack = [];   // open fences, innermost last; all share one char
    let widened = false;

    lines.forEach((line, idx) => {
      const m = _FENCE_LINE.exec(line);
      if (!m) return;
      const run = m[1];
      const info = m[2];
      const char = run[0];
      // A backtick fence may not carry backticks in its info string, so a line
      // like ```a``` is an inline span rather than a fence.
      if (char === "`" && info.includes("`")) return;
      if (stack.length && stack[0].char !== char) return;   // text inside the other fence

      // The longest run of this char inside a block fixes how long its fence
      // has to be to stay closed.
      for (const block of stack) {
        if (run.length > block.maxRun) block.maxRun = run.length;
      }

      if (!info.trim()) {
        let hit = stack.length - 1;
        while (hit >= 0 && run.length < stack[hit].len) hit--;
        if (hit >= 0) {
          stack[hit].closeIdx = idx;
          stack.length = hit;
          return;
        }
        if (stack.length) return;     // shorter than the fence around it: text
      } else if (stack.length) {
        if (run.length < stack[0].len) return;   // a sample the outer fence holds
        stack[0].tainted = true;                 // a fence the author meant literally
        widened = true;
      }

      const block = { openIdx: idx, char, len: run.length, maxRun: run.length, tainted: false, closeIdx: -1 };
      blocks.push(block);
      stack.push(block);
    });

    if (!widened) return text;

    const out = lines.slice();
    for (const block of blocks) {
      if (!block.tainted) continue;
      const run = block.char.repeat(block.maxRun + 1);
      for (const idx of [block.openIdx, block.closeIdx]) {
        if (idx < 0) continue;
        const m = _FENCE_LINE.exec(out[idx]);
        out[idx] = out[idx].slice(0, m[0].length - m[1].length - m[2].length) + run + m[2];
      }
    }
    return out.join("\n");
  }

  // Build the collapsible thinking block HTML for a given rendered-HTML content string.
  // Called by _renderMarkdown after the think-block content has been parsed by marked.
  function _buildThinkingBlock(renderedHtml) {
    return `<details class="thinking-block">` +
      `<summary class="thinking-summary">` +
        `<span class="thinking-chevron">›</span>` +
        `<span class="thinking-label">Thoughts</span>` +
      `</summary>` +
      `<div class="thinking-body">${renderedHtml}</div>` +
    `</details>`;
  }

  // ── Private helpers ────────────────────────────────────────────────────

  function _cacheActiveMessages() {
    // No-op: DOM is no longer cached. History is re-fetched from API on every switch.
  }

  function _restoreMessages(id) {
    // Clear the pane and dedup state; history will be re-fetched from API.
    if (typeof QuoteSelect !== "undefined") QuoteSelect.dismiss();
    RenderTarget.outer().innerHTML = "";
    // The old live tool group is now detached from the document. Reset the
    // stream pointers/phases so subsequent live events rebuild fresh nodes
    // instead of appending to the orphaned group (which would stay invisible
    // until a text message triggers collapseToolGroup()).
    Sessions._liveToolGroup = null;
    Sessions._liveLastToolItem = null;
    _pendingStdoutLines = null;
    window._closeAllPhases?.("incomplete");
    delete _renderedCreatedAt[id];
    _historyState[id]?.controller?.abort();
    delete _historyState[id];
    // Reset scroll tracking when switching sessions
    _userScrolledUp = false;
  }

  // ── Auto-scroll helper ─────────────────────────────────────────────────
  //
  // Track whether user has manually scrolled up. If they haven't, always auto-scroll.
  // If they have, only auto-scroll when they scroll back to bottom themselves.
  //
  // This solves the issue where rapid content streaming causes scrollHeight to grow
  // faster than scrollTop can catch up, incorrectly triggering the "not at bottom" check.

  let _userScrolledUp = false;  // true if user manually scrolled away from bottom

  let _agentsById = null;
  let _agentsLoadingPromise = null;

  function _ensureAgentsLoaded() {
    if (_agentsById) return Promise.resolve(_agentsById);
    if (_agentsLoadingPromise) return _agentsLoadingPromise;
    _agentsLoadingPromise = fetch("/api/agents")
      .then(r => (r.ok ? r.json() : { agents: [] }))
      .then(data => {
        const map = {};
        ((data && data.agents) || []).forEach(a => { map[a.id] = a; });
        _agentsById = map;
        return map;
      })
      .catch(() => (_agentsById = {}))
      .finally(() => { _agentsLoadingPromise = null; });
    return _agentsLoadingPromise;
  }

  function _isAtBottom(container) {
    if (!container) return false;
    const threshold = 150;
    return container.scrollHeight - container.scrollTop - container.clientHeight < threshold;
  }

  function _scrollToBottomIfNeeded(container) {
    if (!container) return;
    // Selecting text is an explicit interaction with the current viewport.
    // Do not let live progress/tool output pull that selection away before the
    // user can click Quote; surface the existing new-message affordance instead.
    if (typeof QuoteSelect !== "undefined" && QuoteSelect.hasActiveSelection()) {
      _showNewMessageBanner();
      return;
    }
    // Only auto-scroll if user hasn't manually scrolled up
    // Once they scroll up, stop auto-scrolling until they scroll back to bottom themselves
    if (!_userScrolledUp) {
      container.scrollTop = container.scrollHeight;
      _hideNewMessageBanner();
    } else {
      _showNewMessageBanner();
    }
  }

  // ── New message notification banner ────────────────────────────────────
  //
  // Shows a floating "New messages ↓" banner when new messages arrive and
  // user is not at the bottom of the message list. Clicking the banner
  // scrolls to bottom and hides it.

  function _showNewMessageBanner() {
    const banner = $("new-message-banner");
    if (!banner) return;
    const label = banner.querySelector("span");
    if (label) {
      const key = Sessions.isHistoricalWindow() ? "chat.nav.latest" : "chat.newMessageHint";
      label.dataset.i18n = key;
      label.textContent = I18n.t(key);
    }
    banner.style.display = "block";
  }

  function _hideNewMessageBanner() {
    const banner = $("new-message-banner");
    if (!banner) return;
    banner.style.display = "none";
  }

  // ── Optimistic user bubbles ───────────────────────────────────────────
  //
  // Switching sessions or re-rendering clears #messages, which detaches any
  // queued wrap. Never stamp or retract a node the user can no longer see —
  // drop it and move on to the next in-flight send.
  function _takePendingBubble() {
    const queue = _activeId && _pendingWebBubbles[_activeId];
    if (!queue) return null;
    let wrap = queue.shift();
    while (wrap && !wrap.parentNode) wrap = queue.shift();
    return wrap || null;
  }

  // ── Empty-state hint ──────────────────────────────────────────────────
  //
  // Shows a small centered hint inside #messages when the message list is
  // empty (e.g. just-created session with no history). Uses a MutationObserver
  // so we don't have to instrument every append/clear call site.

  const _EMPTY_HINT_ID = "chat-empty-hint";

  let _userName        = "";
  let _userNamePromise = null;

  function _loadUserName() {
    if (_userName) return Promise.resolve(_userName);
    if (_userNamePromise) return _userNamePromise;
    _userNamePromise = fetch("/api/profile")
      .then(r => (r.ok ? r.json() : {}))
      .then(d => {
        _userName = (d.user && d.user.name) || "";
        return _userName;
      })
      .catch(() => {
        _userName = "";
        return "";
      })
      .finally(() => { _userNamePromise = null; });
    return _userNamePromise;
  }

  function _applyUserName(name) {
    if (!name) return;
    const el = document.querySelector("#" + _EMPTY_HINT_ID + " .chat-empty-title");
    if (el) el.textContent = I18n.t("chat.empty.title.named", { name });
  }

  function _buildEmptyHintHtml() {
    const chatOnly = window.CLACKY_CHAT_ONLY === true;
    // Chat-only deployments can override the welcome copy via env vars
    // (injected as window.CLACKY_CHAT_ONLY_WELCOME); blanks fall back to i18n.
    const custom = (chatOnly && window.CLACKY_CHAT_ONLY_WELCOME) || {};
    const pick   = (v, fallback) => (typeof v === "string" && v.trim() ? v.trim() : fallback);
    const title = chatOnly
      ? pick(custom.title, I18n.t("chat.empty.chatOnlyTitle"))
      : (_userName
        ? I18n.t("chat.empty.title.named", { name: _userName })
        : I18n.t("chat.empty.title"));
    const subtitle = chatOnly
      ? pick(custom.subtitle, I18n.t("chat.empty.chatOnlySubtitle"))
      : I18n.t("chat.empty.subtitle");
    const prompts = (chatOnly && Array.isArray(custom.prompts) && custom.prompts.length)
      ? custom.prompts.map((p) => String(p == null ? "" : p).trim()).filter(Boolean)
      : [1, 2, 3].map((n) => I18n.t(chatOnly ? "chat.empty.chatOnlyTip" + n : "chat.empty.tip" + n));
    if (!prompts.length) prompts.push(I18n.t("chat.empty.chatOnlyTip1"), I18n.t("chat.empty.chatOnlyTip2"), I18n.t("chat.empty.chatOnlyTip3"));
    if (!chatOnly) _loadUserName().then(_applyUserName);
    const tipsHtml = chatOnly
      ? `<div class="chat-empty-tips">${prompts.map((t) =>
          `<button type="button" class="chat-empty-tip">${escapeHtml(t)}</button>`
        ).join("")}</div>`
      : `<ul class="chat-empty-tips">${prompts.map((t) => `<li>${escapeHtml(t)}</li>`).join("")}</ul>`;
    return `
      <div class="chat-empty-icon" aria-hidden="true">
        <svg xmlns="http://www.w3.org/2000/svg" width="34" height="34" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">
          <path d="M21 11.5a8.38 8.38 0 0 1-.9 3.8 8.5 8.5 0 0 1-7.6 4.7 8.38 8.38 0 0 1-3.8-.9L3 21l1.9-5.7a8.38 8.38 0 0 1-.9-3.8 8.5 8.5 0 0 1 4.7-7.6 8.38 8.38 0 0 1 3.8-.9h.5a8.48 8.48 0 0 1 8 8v.5z"/>
          <circle cx="8.5" cy="12" r="0.9" fill="currentColor" stroke="none"/>
          <circle cx="12" cy="12" r="0.9" fill="currentColor" stroke="none"/>
          <circle cx="15.5" cy="12" r="0.9" fill="currentColor" stroke="none"/>
        </svg>
      </div>
      <div class="chat-empty-title">${escapeHtml(title)}</div>
      <div class="chat-empty-subtitle">${escapeHtml(subtitle)}</div>
      ${tipsHtml}
    `;
  }

  function _updateEmptyHint() {
    const messages = RenderTarget.outer();
    if (!messages) return;
    // Check if there's any real content besides the hint itself. Chat-only
    // hides the history marker via CSS, so it must not count as content there.
    const chatOnly = window.CLACKY_CHAT_ONLY === true;
    const hasReal = Array.from(messages.children).some(
      (el) => el.id !== _EMPTY_HINT_ID &&
        !(chatOnly && el.classList.contains("history-start-marker"))
    );
    const existing = document.getElementById(_EMPTY_HINT_ID);
    // While history is still loading, don't flash the hint — wait until the
    // first fetch completes so we know whether the session is actually empty.
    const loading = !!(_activeId && _historyState[_activeId] && _historyState[_activeId].loading);
    if (hasReal || loading) {
      if (existing) existing.remove();
    } else {
      if (!existing) {
        const el = document.createElement("div");
        el.id = _EMPTY_HINT_ID;
        el.className = "chat-empty-hint";
        el.innerHTML = _buildEmptyHintHtml();
        messages.appendChild(el);
      }
    }
  }

  function _initSectionCollapse() {
    const chatHeader  = document.getElementById("chat-section-header");
    const sessionList = document.getElementById("session-list");
    if (!chatHeader || !sessionList) return;

    if (_chatCollapsed) {
      sessionList.classList.add("chat-section-collapsed");
      chatHeader.classList.add("chat-header-collapsed");
    }

    chatHeader.addEventListener("click", e => {
      if (e.target.closest(".sidebar-divider-actions")) return;
      _chatCollapsed = !_chatCollapsed;
      localStorage.setItem(_CHAT_COLLAPSE_KEY, _chatCollapsed ? "1" : "0");
      sessionList.classList.toggle("chat-section-collapsed", _chatCollapsed);
      chatHeader.classList.toggle("chat-header-collapsed", _chatCollapsed);
    });
  }

  function _initEmptyHint() {
    const messages = RenderTarget.outer();
    if (!messages) return;
    // Re-evaluate whenever children change (append/insertBefore/innerHTML="")
    const observer = new MutationObserver(() => _updateEmptyHint());
    observer.observe(messages, { childList: true });
    // Re-render hint text on language change
    document.addEventListener("langchange", () => {
      const existing = document.getElementById(_EMPTY_HINT_ID);
      if (existing) existing.innerHTML = _buildEmptyHintHtml();
    });
    // Chat-only example prompts: click to drop the question into the composer
    messages.addEventListener("click", (e) => {
      const btn = e.target.closest(".chat-empty-tip");
      if (!btn) return;
      const input = $("user-input");
      if (!input) return;
      Composer.setText(input, btn.textContent || "");
      Composer.focusEnd(input);
    });
    // Initial paint
    _updateEmptyHint();
  }

  function _initNewMessageBanner() {
    const banner = $("new-message-banner");
    const messages = RenderTarget.outer();
    if (!banner || !messages) return;
    
    // Click to scroll to bottom
    banner.addEventListener("click", () => {
      if (Sessions.isHistoricalWindow()) {
        Sessions.loadLatestHistory();
        return;
      }
      messages.scrollTop = messages.scrollHeight;
      _userScrolledUp = false;
      _hideNewMessageBanner();
    });

    // Single source of truth for "is the user browsing history?": the scroll
    // position itself. Every scrolling method — mouse wheel, dragging the
    // scrollbar, keyboard (Up/PageUp/Home/Space), touch swipe and momentum
    // scrolling — funnels through the `scroll` event, so reading the position
    // here covers them all with no blind spots.
    //
    // The previous approach instead listened to specific input events
    // (wheel/keydown/touchmove) to *infer* intent. Dragging the scrollbar
    // fires `scroll` but none of those, so it was never detected and AI
    // messages kept yanking the view back to the bottom — see C-5629.
    //
    // Streaming-append safety: appending content grows scrollHeight but leaves
    // scrollTop untouched (verified in-browser, even with overflow-anchor:auto),
    // so a content update never moves us "away from bottom" and never trips a
    // false positive here. The 150px threshold in _isAtBottom is extra slack.
    messages.addEventListener("scroll", () => {
      if (_isAtBottom(messages) && !Sessions.isHistoricalWindow()) {
        _userScrolledUp = false;
        _hideNewMessageBanner();
      } else {
        _userScrolledUp = true;
      }
    });
  }

  // ── New session controls (split button + welcome + modal) ──────────────
  //
  // Wires up every button/interaction that kicks off session creation:
  //   - "+ New Session" inline split-button (quick create — directly creates a plain session)
  //   - "▾" arrow button (navigates to /#new for advanced options)
  //   - "+ New Session" big button on the welcome screen
  //   - New Session Modal: close / cancel / create / overlay click / browse
  //   - Load-more button (rendered dynamically by renderList)
  //
  // All elements below are static in index.html and therefore must exist —
  // we call addEventListener directly (no ?. / no `if` guards). If any is
  // missing, it means HTML and JS drifted and we want the loud error.
  function _initNewSessionControls() {
    // Main button: directly create a plain session using the last-used agent.
    const _btnNewInline = document.getElementById("btn-new-session-inline");
    _btnNewInline.addEventListener("click", async () => {
        if (_btnNewInline.disabled) return;
        _btnNewInline.disabled = true;
        try {
          const session = await NewSessionStore.createSession({ existingSessions: _sessions, useDefaults: true });
          if (!session) return;
          // Add to local list immediately so renderList shows it and findOrFetch
          // can locate it synchronously (without a round-trip to the API).
          if (!_sessions.find(s => s.id === session.id)) {
            _sessions.unshift(session);
          }
          location.hash = `session/${session.id}`;
        } finally {
          _btnNewInline.disabled = false;
        }
      });

    // Arrow button: hover (CSS) shows menu. Menu item navigates to /#new on click.
    document.getElementById("btn-new-session-goto-advanced")
      .addEventListener("click", () => { location.hash = "#new"; });

    document.addEventListener("click", (e) => {
      if (e.target && e.target.id === "btn-load-more-sessions") {
        Sessions.loadMore();
      }
    });
  }

  // ── Composer: attachments, send button, and sendMessage ────────────────
  //
  // Everything below is the "composer" — the input box at the bottom of
  // the chat panel and the user-attached image/file pipeline. It owns:
  //   - In-memory staging buffers for pending images and files (_pendingImages / _pendingFiles)
  //   - Client-side image compression (scale down + progressive JPEG quality)
  //   - File upload via POST /api/upload (documents only, not images)
  //   - Preview strip rendering (image thumbnails + file cards)
  //   - Drag-drop, paste, and "+ attach" button → file pipeline
  //   - sendMessage() — assembles content + files and dispatches over WS
  //
  // Scope: everything here is strictly session-scoped. The pending buffers
  // are cleared on each send and saved/restored across session switches via
  // _attachmentDrafts (mirroring the _drafts Map for text, which alone also
  // survives a reload).
  //
  // Bindings set up by _initComposer() — wired in Sessions.init() below.

  const _pendingImages = [];
  const _pendingFiles  = [];
  let   _imageSeq      = 0;
  const MAX_IMAGE_SIZE        = 5 * 1024 * 1024;   // 5 MB — hard reject before compression
  const MAX_IMAGE_BYTES_SEND  = 512 * 1024;         // 512 KB — target after compression
  const MAX_IMAGE_LONG_EDGE   = 1920;               // px — scale down if larger
  const MAX_FILE_BYTES = 300 * 1024 * 1024;  // 300 MB
  const ACCEPTED_IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"];

  function _isAcceptedImage(file) {
    if (!file) return false;
    return ACCEPTED_IMAGE_TYPES.includes(file.type);
  }

  function _fileIcon(name) {
    return Clacky.WorkspaceView.fileIcon(name || "");
  }

  // Single source of truth for the file-attachment chip in a user bubble.
  // Both the optimistic send path and the history/live replay paths render
  // through here, so a badge never renders two different ways for one file.
  function _attachmentBadge(name, mimeType, filePath) {
    const fname = name || "file";
    const lower = fname.toLowerCase();
    const ext   = (fname.split(".").pop() || "file").toUpperCase();
    // ".tar.gz" would otherwise show as just GZ
    const displayExt = lower.endsWith(".tar.gz") ? "TAR.GZ" : ext;
    const tag = filePath ? "button" : "span";
    const attrs = filePath
      ? ` type="button" class="msg-pdf-badge msg-file-open" data-file-path="${encodeURIComponent(filePath)}"`
      : ` class="msg-pdf-badge"`;
    return `<${tag}${attrs}>` +
      `<span class="msg-pdf-badge-icon">${_fileIcon(fname)}</span>` +
      `<span class="msg-pdf-badge-info">` +
        `<span class="msg-pdf-badge-name">${escapeHtml(fname)}</span>` +
        `<span class="msg-pdf-badge-type">${escapeHtml(displayExt)}</span>` +
      `</span>` +
    `</${tag}>`;
  }

  // Compress an image File/Blob to a data URL within MAX_IMAGE_BYTES_SEND.
  // PNG: keep as PNG to preserve alpha/transparency; scale down if too large.
  // Other formats (JPEG/GIF/WEBP): scale down, then reduce JPEG quality until small enough.
  // GIF is not compressible via Canvas — rendered as JPEG (LLMs only see first frame anyway).
  function _compressImage(file) {
    return new Promise((resolve, reject) => {
      const reader = new FileReader();
      reader.onerror = () => reject(new Error("Failed to read image"));
      reader.onload = e => {
        const img = new Image();
        img.onerror = () => reject(new Error("Failed to decode image"));
        img.onload = () => {
          // Scale down if needed
          let { width, height } = img;
          if (width > MAX_IMAGE_LONG_EDGE || height > MAX_IMAGE_LONG_EDGE) {
            const ratio = Math.min(MAX_IMAGE_LONG_EDGE / width, MAX_IMAGE_LONG_EDGE / height);
            width  = Math.round(width  * ratio);
            height = Math.round(height * ratio);
          }

          const canvas = document.createElement("canvas");
          canvas.width  = width;
          canvas.height = height;
          const ctx = canvas.getContext("2d");
          ctx.drawImage(img, 0, 0, width, height);

          // PNG: keep as PNG to preserve alpha/transparency.
          // Other formats (JPEG/GIF/WEBP): convert to JPEG (no alpha needed).
          const isPNG = file.type === "image/png";
          if (isPNG) {
            let dataUrl = canvas.toDataURL("image/png");
            // If PNG is still too large, scale down further
            let scale = 0.9;
            while (dataUrl.length * 0.75 > MAX_IMAGE_BYTES_SEND && scale > 0.3) {
              const sw = Math.round(width * scale);
              const sh = Math.round(height * scale);
              canvas.width  = sw;
              canvas.height = sh;
              ctx.drawImage(img, 0, 0, sw, sh);
              dataUrl = canvas.toDataURL("image/png");
              scale -= 0.1;
            }
            resolve(dataUrl);
          } else {
            let quality = 0.85;
            let dataUrl = canvas.toDataURL("image/jpeg", quality);
            while (dataUrl.length * 0.75 > MAX_IMAGE_BYTES_SEND && quality > 0.2) {
              quality -= 0.1;
              dataUrl = canvas.toDataURL("image/jpeg", quality);
            }
            resolve(dataUrl);
          }
        };
        img.src = e.target.result;
      };
      reader.readAsDataURL(file);
    });
  }

  function _addImageFile(file) {
    if (!ACCEPTED_IMAGE_TYPES.includes(file.type)) {
      alert(I18n.t("chat.file.unsupportedType", { type: file.type }));
      return;
    }
    if (file.size > MAX_IMAGE_SIZE) {
      alert(I18n.t("chat.file.imageTooLarge", { name: file.name, max: "5 MB" }));
      return;
    }
    const seq = ++_imageSeq;
    const ext = (file.name.split('.').pop() || 'png').toLowerCase();
    const displayName = `IMG_${String(seq).padStart(3, '0')}.${ext}`;

    _compressImage(file)
      .then(dataUrl => {
        _pendingImages.push({ dataUrl, name: displayName, mimeType: file.type === "image/png" ? "image/png" : "image/jpeg", seq });
        _renderAttachmentPreviews();
        $("user-input").focus();
      })
      .catch(err => alert(I18n.t("chat.file.processFailed", { msg: err.message })));
  }

  function _addGenericFile(file) {
    if (file.size > MAX_FILE_BYTES) {
      alert(I18n.t("chat.file.tooLarge", { name: file.name, max: "300 MB" }));
      return;
    }
    // Upload file to server via HTTP — only the path is returned, no base64 in memory
    const formData = new FormData();
    formData.append("file", file);
    fetch("/api/upload", { method: "POST", body: formData })
      .then(r => r.json())
      .then(data => {
        if (!data.ok) { alert(I18n.t("chat.file.uploadFailed", { msg: data.error })); return; }
        _pendingFiles.push({
          name:      data.name,
          path:      data.path,
          mime_type: file.type
        });
        _renderAttachmentPreviews();
        setTimeout(() => $("user-input").focus(), 100);
      })
      .catch(err => alert(`Upload error: ${err.message}`));
  }

  function _addAttachmentFile(file) {
    if (_isAcceptedImage(file)) {
      _addImageFile(file);
    } else {
      _addGenericFile(file);
    }
  }

  // A path-staged file has no browser File to read a type from, and only images
  // need one: the backend routes image/* through the vision pipeline by MIME.
  const IMAGE_MIME_BY_EXT = {
    png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg",
    gif: "image/gif", webp: "image/webp"
  };

  function _mimeTypeForName(name) {
    const ext = String(name || "").split(".").pop().toLowerCase();
    return IMAGE_MIME_BY_EXT[ext] || "";
  }

  // Must match what /api/local-image serves (LOCAL_PREVIEW_IMAGE_EXTENSIONS), or the thumbnail breaks.
  const IMAGE_FILE_EXTENSIONS = new Set(["png", "jpg", "jpeg", "gif", "webp", "svg"]);

  function _isImageAttachment(file) {
    const ext = String(file?.name || "").split(".").pop().toLowerCase();
    return IMAGE_FILE_EXTENSIONS.has(ext);
  }

  function _attachmentImageUrl(filePath) {
    if (!filePath) return "";
    const path = window.Clacky?.Workspace?.absPath
      ? Clacky.Workspace.absPath(filePath)
      : filePath;
    return `/api/local-image?path=${encodeURIComponent(path)}`;
  }

  function _openAttachment(filePath) {
    return !!(filePath && window.Clacky?.WorkspaceView?.openFile(filePath));
  }

  // Stage a file the caller only knows by path — the Files tab hands over the
  // entries listed by /api/sessions/:id/files. The path itself travels with the
  // message (no /api/upload copy), so the agent parses the file where it lives.
  function attachWorkspaceFile(entry) {
    const filePath = entry && entry.path;
    if (!filePath) return false;

    const name = entry.name || filePath.split(/[\\/]/).pop();
    if (entry.size > MAX_FILE_BYTES) {
      alert(I18n.t("chat.file.tooLarge", { name: name, max: "300 MB" }));
      return false;
    }

    _pendingFiles.push({ name: name, path: filePath, mime_type: _mimeTypeForName(name) });
    _renderAttachmentPreviews();
    const input = $("user-input");
    if (input) input.focus();
    return true;
  }

  function _readDraft(id) {
    if (!id) return "";
    try {
      const stored = localStorage.getItem(_DRAFT_PREFIX + id);
      if (stored != null) return stored;
    } catch (_e) {}
    return _drafts.get(id) || "";
  }

  // Only trailing whitespace is dropped: restored quote chips re-add the space after each.
  function _storeDraft(id, text) {
    if (!id) return;
    const value = (text || "").trimEnd();
    if (value) _drafts.set(id, value);
    else _drafts.delete(id);
    try {
      if (value) localStorage.setItem(_DRAFT_PREFIX + id, value);
      else localStorage.removeItem(_DRAFT_PREFIX + id);
    } catch (_e) {}
  }

  function _renderAttachmentPreviews() {
    const strip = $("image-preview-strip");
    strip.innerHTML = "";
    const hasContent = _pendingImages.length > 0 || _pendingFiles.length > 0;
    if (!hasContent) {
      strip.style.display = "none";
      return;
    }
    strip.style.display = "flex";

    // Render image thumbnails
    _pendingImages.forEach((img, idx) => {
      const item = document.createElement("div");
      item.className = "img-preview-item";
      item.title = img.name;
      const thumbnail = document.createElement("img");
      thumbnail.className = "img-preview-thumb";
      thumbnail.src = img.dataUrl;
      thumbnail.alt = img.name;
      const removeBtn = document.createElement("button");
      removeBtn.className = "img-preview-remove";
      removeBtn.textContent = "✕";
      removeBtn.title = I18n.t("tooltip.remove");
      removeBtn.addEventListener("click", () => {
        _pendingImages.splice(idx, 1);
        _renderAttachmentPreviews();
      });
      item.appendChild(thumbnail);
      item.appendChild(removeBtn);
      strip.appendChild(item);
    });

    // Render path-backed images as thumbnails, matching uploaded images while
    // preserving their original attachment path in the outgoing payload.
    _pendingFiles.forEach((f, idx) => {
      if (_isImageAttachment(f)) {
        const item = document.createElement("div");
        item.className = "img-preview-item";
        item.title = f.name;
        const thumbnail = document.createElement("img");
        thumbnail.className = "img-preview-thumb";
        thumbnail.src = _attachmentImageUrl(f.path);
        thumbnail.alt = f.name;
        const removeBtn = document.createElement("button");
        removeBtn.className = "img-preview-remove";
        removeBtn.textContent = "✕";
        removeBtn.title = I18n.t("tooltip.remove");
        removeBtn.addEventListener("click", () => {
          _pendingFiles.splice(idx, 1);
          _renderAttachmentPreviews();
        });
        item.appendChild(thumbnail);
        item.appendChild(removeBtn);
        strip.appendChild(item);
        return;
      }

      // PDF, ZIP, DOC, XLS, PPT, etc. open through the existing Files viewer.
      const item = document.createElement("div");
      item.className = "pdf-preview-item pdf-preview-item--clickable";
      item.title = f.name;

      const openBtn = document.createElement("button");
      openBtn.type = "button";
      openBtn.className = "pdf-preview-open";
      openBtn.addEventListener("click", () => _openAttachment(f.path));

      const icon = document.createElement("div");
      icon.className = "pdf-preview-icon";
      icon.innerHTML = _fileIcon(f.name);

      const info = document.createElement("div");
      info.className = "pdf-preview-info";

      const name = document.createElement("div");
      name.className = "pdf-preview-name";
      name.textContent = f.name;

      const typeLabel = document.createElement("div");
      typeLabel.className = "pdf-preview-type";
      const _lowerName = (f.name || "").toLowerCase();
      typeLabel.textContent = _lowerName.endsWith(".tar.gz")
        ? "TAR.GZ"
        : (f.name.split(".").pop() || "file").toUpperCase();

      info.appendChild(name);
      info.appendChild(typeLabel);

      const removeBtn = document.createElement("button");
      removeBtn.className = "pdf-preview-remove";
      removeBtn.textContent = "✕";
      removeBtn.title = I18n.t("tooltip.remove");
      removeBtn.addEventListener("click", () => {
        _pendingFiles.splice(idx, 1);
        _renderAttachmentPreviews();
      });

      openBtn.appendChild(icon);
      openBtn.appendChild(info);
      item.appendChild(openBtn);
      item.appendChild(removeBtn);
      strip.appendChild(item);
    });
  }

  // ── sendMessage ────────────────────────────────────────────────────────
  let _sending = false;

  // Countdown state is per session; only the backend decides when to continue.
  const _feedbackCountdowns = new Map();
  function _renderFeedbackCountdown() {
    const state = _feedbackCountdowns.get(Sessions.activeId);
    document.querySelectorAll(".feedback-card:not(.feedback-card--submitted) .feedback-status").forEach(el => {
      el.textContent = state?.deadline_ms != null
        ? I18n.t("chat.feedback_countdown", {
            seconds: Math.max(0, Math.ceil((state.deadline_ms - Date.now()) / 1000))
          })
        : I18n.t("chat.feedback_waiting");
    });
  }

  function _hasPendingFeedback() {
    return !!document.querySelector(".feedback-card:not(.feedback-card--submitted)");
  }

  function _refreshFeedbackStatus() {
    _renderFeedbackCountdown();
    const session = Sessions._lastSession;
    if (session && session.id === Sessions.activeId) {
      Sessions.updateStatusBar(session.status);
      Sessions.updateInfoBar(session);
    }
  }

  function _interveneFeedbackCountdown() {
    const state = _feedbackCountdowns.get(Sessions.activeId);
    if (!state || state.intervened) return;
    state.intervened = true;
    state.deadline_ms = null;
    WS.send({ type: "feedback_intervene", session_id: Sessions.activeId, request_id: state.request_id });
    _renderFeedbackCountdown();
  }

  // ── ask_user feedback card ────────────────────────────────────────────
  //
  // The backend always sends a normalized `questions` array, but older stored
  // sessions only carry the flat question/context/options triple.

  function _normalizeFeedbackQuestions(questions, question, options) {
    if (Array.isArray(questions) && questions.length > 0) {
      return questions
        .filter(q => q && typeof q === "object" && String(q.question || "").trim())
        .map(q => ({
          question: String(q.question).trim(),
          description: String(q.description || "").trim(),
          options: Array.isArray(q.options) ? q.options.map(String) : [],
          multi: q.multi === true,
          allow_free_text: q.allow_free_text === true,
          recommended: Number.isInteger(q.recommended) ? q.recommended : null,
        }));
    }

    const text = String(question || "").trim();
    if (!text) return [];
    const opts = Array.isArray(options) ? options.map(String) : [];
    return [{
      question: text,
      description: "",
      options: opts,
      multi: false,
      allow_free_text: opts.length === 0,
      recommended: null,
    }];
  }

  // answered: i18n status key of a closed card, or falsy while it awaits input.
  function _buildFeedbackCard(list, context, answered) {
    // Multiple open questions are walked one at a time. A submitted card is a
    // read-only record, so it stacks instead — hiding past questions there
    // would lose what was actually asked.
    const stepped = list.length > 1 && !answered;
    const card = document.createElement("div");
    card.className = answered ? "feedback-card feedback-card--submitted" : "feedback-card";

    let html = "";
    if (context && context.trim()) {
      html += `<div class="feedback-context msg-assistant">${_renderMarkdown(context)}</div>`;
    }

    if (stepped) {
      html += `<div class="feedback-steps">` +
              `<span class="feedback-step-label">` +
              `${escapeHtml(I18n.t("chat.feedback_step", { cur: 1, total: list.length }))}</span>` +
              `<span class="feedback-dots">`;
      list.forEach((_, i) => {
        html += `<button class="feedback-dot${i === 0 ? " is-active" : ""}" data-step="${i}"></button>`;
      });
      html += `</span></div>`;
    }

    list.forEach((q, qi) => {
      const stepCls = stepped ? ` feedback-q--step${qi === 0 ? " is-active" : ""}` : "";
      html += `<div class="feedback-q${stepCls}" data-question-index="${qi}">`;
      // In stepped mode the "2 / 3" header already locates the question.
      const label = list.length > 1 && !stepped ? `${qi + 1}. ${q.question}` : q.question;
      html += `<div class="feedback-question msg-assistant">${_renderMarkdown(label)}</div>`;
      if (q.description) {
        html += `<div class="feedback-desc msg-assistant">${_renderMarkdown(q.description)}</div>`;
      }
      html += `<div class="feedback-options">`;
      q.options.forEach((opt, oi) => {
        const selected = q.recommended === oi ? " is-selected" : "";
        const rec = q.recommended === oi
          ? `<span class="feedback-rec">${escapeHtml(I18n.t("chat.feedback_recommended"))}</span>` : "";
        html += `<button class="feedback-option-btn${selected}" data-question-index="${qi}" data-option-index="${oi}"` +
                `${answered ? " disabled" : ""}>${escapeHtml(opt)}${rec}</button>`;
      });
      html += `</div>`;
      if (q.allow_free_text) {
        html += `<input type="text" class="feedback-free-text" data-question-index="${qi}"` +
                ` placeholder="${escapeHtml(I18n.t("chat.feedback_other"))}"${answered ? " disabled" : ""}>`;
      }
      html += `</div>`;
    });

    html += `<div class="feedback-actions"><span class="feedback-status">${escapeHtml(I18n.t(answered || "chat.feedback_waiting"))}</span>`;
    if (stepped) {
      html += `<button class="feedback-nav-btn feedback-back-btn" disabled>` +
              `${escapeHtml(I18n.t("chat.feedback_back"))}</button>` +
              `<button class="feedback-nav-btn feedback-next-btn">` +
              `${escapeHtml(I18n.t("chat.feedback_next"))}</button>`;
    }
    html += `<button class="btn-primary feedback-submit-btn"${answered ? " disabled" : ""}` +
            `${stepped ? " hidden" : ""}>${escapeHtml(I18n.t("chat.feedback_submit"))}</button>`;
    html += `</div>`;

    card.innerHTML = html;
    if (!answered) _wireFeedbackCard(card, list, stepped);
    return card;
  }

  function _feedbackAnswerFor(card, list, qi) {
    const picked = Array.from(
      card.querySelectorAll(`.feedback-option-btn.is-selected[data-question-index="${qi}"]`)
    ).map(b => list[qi].options[Number(b.dataset.optionIndex)]);

    const freeInput = card.querySelector(`.feedback-free-text[data-question-index="${qi}"]`);
    const free = freeInput ? freeInput.value.trim() : "";
    if (free) picked.push(free);
    return picked;
  }

  function _submitFeedbackCard(card, list) {
    const lines = [];
    list.forEach((q, qi) => {
      const picked = _feedbackAnswerFor(card, list, qi);
      if (picked.length === 0) return;

      lines.push(list.length > 1 ? `${q.question}: ${picked.join("; ")}` : picked.join("; "));
    });

    if (lines.length === 0) return false;

    card.querySelectorAll(".feedback-option-btn, .feedback-submit-btn, .feedback-free-text, .feedback-nav-btn")
        .forEach(el => { el.disabled = true; });
    card.classList.add("feedback-card--submitted");
    card.querySelector(".feedback-status").textContent = I18n.t("chat.feedback_answered");

    const input = $("user-input");
    if (input) Composer.setText(input, lines.join("\n"));
    _sendMessage();
    return true;
  }

  function _wireFeedbackCard(card, list, stepped) {
    let step = 0;

    const showStep = (target) => {
      step = Math.max(0, Math.min(list.length - 1, target));
      card.querySelectorAll(".feedback-q--step").forEach((el, i) => {
        el.classList.toggle("is-active", i === step);
      });
      card.querySelectorAll(".feedback-dot").forEach((d, i) => {
        d.classList.toggle("is-active", i === step);
        d.classList.toggle("is-done", i < step);
      });
      const label = card.querySelector(".feedback-step-label");
      if (label) label.textContent = I18n.t("chat.feedback_step", { cur: step + 1, total: list.length });

      const last = step === list.length - 1;
      const back = card.querySelector(".feedback-back-btn");
      const next = card.querySelector(".feedback-next-btn");
      const submit = card.querySelector(".feedback-submit-btn");
      if (back) back.disabled = step === 0;
      if (next) next.hidden = last;
      if (submit) submit.hidden = !last;

      const free = card.querySelector(`.feedback-free-text[data-question-index="${step}"]`);
      if (free) free.focus();
    };

    // Enter and the submit button must agree: a stepped card never sends a
    // partial answer, it jumps back to the first unanswered question instead.
    const trySubmit = () => {
      if (stepped) {
        const blank = list.findIndex((_, i) => _feedbackAnswerFor(card, list, i).length === 0);
        if (blank !== -1) { showStep(blank); return; }
      }
      _submitFeedbackCard(card, list);
    };

    card.querySelectorAll(".feedback-option-btn").forEach(btn => {
      btn.onclick = () => {
        const qi = Number(btn.dataset.questionIndex);

        if (!list[qi].multi) {
          card.querySelectorAll(`.feedback-option-btn[data-question-index="${qi}"]`)
              .forEach(b => b.classList.remove("is-selected"));
          btn.classList.add("is-selected");
          // Picking the only answer this question needs moves things along;
          // multi-select and free-text questions still wait for Next.
          if (stepped && !list[qi].allow_free_text && qi < list.length - 1) {
            setTimeout(() => showStep(qi + 1), 180);
          }
        } else {
          btn.classList.toggle("is-selected");
        }
      };
    });

    if (stepped) {
      const back = card.querySelector(".feedback-back-btn");
      const next = card.querySelector(".feedback-next-btn");
      if (back) back.onclick = () => showStep(step - 1);
      if (next) next.onclick = () => showStep(step + 1);

      card.querySelectorAll(".feedback-dot").forEach(dot => {
        dot.onclick = () => showStep(Number(dot.dataset.step));
      });

      // IME.track so confirming a composition candidate is not read as Enter.
      card.querySelectorAll(".feedback-free-text").forEach(input => {
        const ime = IME.track(input);
        input.onkeydown = (e) => {
          if (e.key !== "Enter" || ime.isComposing(e)) return;
          e.preventDefault();
          if (step === list.length - 1) trySubmit();
          else showStep(step + 1);
        };
      });

      showStep(0);
    }

    const submit = card.querySelector(".feedback-submit-btn");
    if (submit) submit.onclick = trySubmit;
  }

  // Render a reference chip (file/directory/session/quote) as a bubble badge.
  // Quote references carry a verbatim excerpt instead of a name: the badge shows
  // it truncated to one line (.msg-quote-badge), the tooltip carries the whole
  // thing plus the provenance line.
  function _renderMentionBadge(chip) {
    if (chip.type === "quote") {
      const title = chip.label ? chip.label + "\n" + chip.text : chip.text;
      return `<span class="msg-mention-badge msg-quote-badge" title="${escapeHtml(title)}">` +
        `<span class="msg-mention-badge-icon">${QuoteSelect.icon(13)}</span>` +
        `<span class="msg-mention-badge-name">${escapeHtml(chip.text)}</span>` +
        `</span>`;
    }
    const path = chip.type === "session"
      ? MentionAC.icons.message
      : (chip.type === "directory" ? MentionAC.icons.folder : MentionAC.icons.file);
    const linked = chip.type === "session" && chip.session_id;
    const open = linked
      ? `<a class="msg-mention-badge" href="#session/${encodeURIComponent(chip.session_id)}">`
      : `<span class="msg-mention-badge">`;
    return open +
      `<span class="msg-mention-badge-icon">${MentionAC.svgHtml(path, 13)}</span>` +
      `<span class="msg-mention-badge-name">${escapeHtml(chip.name || chip.session_id || "")}</span>` +
      (linked ? `</a>` : `</span>`);
  }

  // Assemble the inner HTML of a user bubble from a history_user_message event.
  // Shared by history replay and the live WS path so a message renders
  // identically whether it just arrived or came back from disk.
  function _buildUserBubbleHtml(ev) {
    let html = "";
    const images = Array.isArray(ev.images) ? ev.images : [];
    const attachments = Array.isArray(ev.attachments) ? ev.attachments : [];
    if (Array.isArray(ev.references) && ev.references.length > 0) {
      html += ev.references.map(_renderMentionBadge).join(" ");
      if (ev.content || images.length > 0 || attachments.length > 0) html += "<br>";
    }
    if (images.length > 0) {
      html += images.map(src => {
        if (src && src.startsWith("pdf:")) return _attachmentBadge(src.slice(4));
        if (src && src.startsWith("expired:")) {
          const fname = src.slice(8);
          return `<span class="msg-pdf-badge msg-image-expired">` +
            `<span class="msg-pdf-badge-icon">🖼️</span>` +
            `<span class="msg-pdf-badge-info">` +
              `<span class="msg-pdf-badge-name">${escapeHtml(fname || "image")}</span>` +
              `<span class="msg-pdf-badge-type">${I18n.t("chat.image_expired") || "Expired"}</span>` +
            `</span>` +
          `</span>`;
        }
        return `<img src="${escapeHtml(src)}" alt="image" class="msg-image-thumb">`;
      }).join("");
      if (attachments.length > 0) html += " ";
      else if (ev.content) html += "<br>";
    }
    if (attachments.length > 0) {
      html += attachments.map(file => _attachmentBadge(file.name, file.type, file.path)).join(" ");
      if (ev.content) html += "<br>";
    }
    return html + SkillAC.renderUserMessageHtml(ev.content || "", ev.skill_command, ev.skill_command_display);
  }

  function _closeInputBehaviorMenu(restoreFocus = false) {
    const menu = $("input-behavior-menu");
    const toggle = $("input-behavior-toggle");
    if (menu) menu.hidden = true;
    toggle?.setAttribute("aria-expanded", "false");
    if (restoreFocus) toggle?.focus();
  }

  function _updateInputBehavior(status = Sessions.find(Sessions.activeId)?.status) {
    const running = status === "running";
    const control = $("input-behavior-control");
    const mode = $("input-behavior")?.value || "queue";
    if (control) control.hidden = !running;
    if (!running) _closeInputBehaviorMenu();
    document.querySelectorAll("[data-input-behavior]").forEach(button => {
      button.setAttribute("aria-checked", String(button.dataset.inputBehavior === mode));
    });
    const label = I18n.t(`chat.input.${mode}Mode`);
    $("input-behavior-toggle")?.setAttribute("aria-label", I18n.t("chat.input.behaviorTitle") + ": " + label);
  }

  async function _sendMessage() {
    if (_sending) return;
    const input   = $("user-input");
    const typed   = Composer.text(input).trim();
    const quotes  = (typeof QuoteSelect !== "undefined") ? QuoteSelect.toReferences() : [];
    const mentionChips = Composer.chips(input);
    // Quotes travel as references, not as text in the body — the chip the user
    // staged is a UI affordance, and the sent bubble re-renders it as a badge.
    const content = typed;
    if (!content && quotes.length === 0 && mentionChips.length === 0 && _pendingImages.length === 0 && _pendingFiles.length === 0) return;
    if (!Sessions.activeId) return;

    if (!WS.ready) {
      const hint = $("ws-disconnect-hint");
      if (hint) {
        hint.textContent = I18n.t("chat.disconnected.hint");
        hint.style.display = "block";
        hint.style.opacity = "1";
        clearTimeout(hint._hideTimer);
        hint._hideTimer = setTimeout(() => {
          hint.style.opacity = "0";
          setTimeout(() => { hint.style.display = "none"; }, 400);
        }, 2000);
      }
      return;
    }

    _sending = true;
    if (Sessions.isHistoricalWindow()) {
      const id = Sessions.activeId;
      const loaded = await Sessions.loadLatestHistory();
      if (!loaded || Sessions.activeId !== id) { _sending = false; return; }
    }

    let bubbleHtml = content ? SkillAC.renderUserMessageHtml(content) : "";
    const badgeChips = quotes.concat(mentionChips);
    if (badgeChips.length > 0) {
      const chipBadges = badgeChips.map(_renderMentionBadge).join(" ");
      bubbleHtml = chipBadges + (bubbleHtml ? "<br>" + bubbleHtml : "");
    }
    if (_pendingImages.length > 0) {
      const thumbs = _pendingImages
        .map(img => `<img src="${img.dataUrl}" alt="${escapeHtml(img.name)}" class="msg-image-thumb">`)
        .join("");
      bubbleHtml = thumbs + (bubbleHtml ? "<br>" + bubbleHtml : "");
    }
    if (_pendingFiles.length > 0) {
      const attachments = _pendingFiles.map(f => _isImageAttachment(f)
        ? `<img src="${_attachmentImageUrl(f.path)}" alt="${escapeHtml(f.name)}" class="msg-image-thumb">`
        : _attachmentBadge(f.name, f.mime_type, f.path)
      ).join(" ");
      bubbleHtml = attachments + (bubbleHtml ? "<br>" + bubbleHtml : "");
    }
    Sessions.noteOptimisticUserBubble(Sessions.appendMsg("user", bubbleHtml, { time: new Date() }));

    // Merge images and files into unified files array for WS payload.
    _pendingImages.sort((a, b) => a.seq - b.seq);

    const files = [
      ..._pendingImages.map(img => ({
        name:      img.name,
        mime_type: img.mimeType || "image/jpeg",
        data_url:  img.dataUrl
      })),
      ..._pendingFiles.map(f => ({
        name:      f.name,
        path:      f.path,
        mime_type: f.mime_type
      })),
      ...mentionChips
        .filter(c => c.type === "file" || c.type === "directory")
        .map(c => ({ name: c.name, path: c.path, reference: true }))
    ];
    const references = quotes.concat(mentionChips.map(c => {
      const ref = { type: c.type, name: c.name };
      if (c.type === "session") ref.session_id = c.session_id;
      else ref.path = c.path;
      return ref;
    }));
    _pendingImages.length = 0;
    _pendingFiles.length  = 0;
    _imageSeq = 0;
    _renderAttachmentPreviews();

    _interveneFeedbackCountdown();
    WS.send({ type: "message", session_id: Sessions.activeId, content, files, references, lang: I18n.lang() });

    // Disable any pending feedback cards — user has replied (either by clicking
    // an option button or by typing directly). The backend has already consumed
    // the feedback; make the frontend reflect that immediately.
    document.querySelectorAll(".feedback-card:not(.feedback-card--submitted)").forEach(card => {
      card.querySelectorAll("button, input")
          .forEach(el => { el.disabled = true; });
      card.classList.add("feedback-card--submitted");
      card.querySelector(".feedback-status").textContent = I18n.t("chat.feedback_answered");
    });
    _refreshFeedbackStatus();

    Composer.clear(input);
    if (typeof QuoteSelect !== "undefined") QuoteSelect.clear();
    _storeDraft(Sessions.activeId, "");
    _attachmentDrafts.delete(Sessions.activeId);
    _quoteDrafts.delete(Sessions.activeId);
    setTimeout(() => { _sending = false; }, 300);
  }

  // ── Composer bindings ──────────────────────────────────────────────────
  // Wires up the send button, attach button, file picker, drag-drop, paste,
  // and IME composition tracking. All targets are static in index.html.
  function _initComposer() {
    const chatOnly = window.CLACKY_CHAT_ONLY === true;
    // @ mention autocomplete — registered before Composer/SkillAC so its
    // keydown stopImmediatePropagation wins over chip deletion / Enter-send.
    if (!chatOnly && typeof MentionAC !== "undefined") {
      MentionAC.attach({
        input:         "user-input",
        menu:          "mention-autocomplete",
        getSessionId:  () => Sessions.activeId,
        getWorkingDir: () => {
          const s = Sessions.find(Sessions.activeId);
          return s ? (s.working_dir || "") : "";
        },
      });
    }
    // contenteditable composer: chip deletion, plain-text paste, Shift+Enter,
    // and ArrowUp/Down recall of this session's sent messages.
    Composer.init($("user-input"), {
      getHistory: () => Array.from(
        RenderTarget.outer().querySelectorAll(".msg-user-wrap .msg-user"),
        el => _extractUserBubbleText(el)
      ).filter(Boolean),
    });
    setInterval(_renderFeedbackCountdown, 250);
    document.addEventListener("input", (e) => {
      if (e.target.closest?.("#user-input, .feedback-free-text")) _interveneFeedbackCountdown();
      if (e.target.id === "user-input") _storeDraft(_activeId, Composer.text(e.target));
    });
    document.addEventListener("click", (e) => {
      if (e.target.closest?.(".feedback-option-btn, .feedback-nav-btn, .feedback-dot")) {
        _interveneFeedbackCountdown();
      }
    }, true);

    const modeButton = $("sib-mode");
    const modeMenu = $("sib-mode-menu");
    const closeModeMenu = () => {
      modeMenu.hidden = true;
      modeButton.setAttribute("aria-expanded", "false");
      modeButton.classList.remove("is-open");
    };
    modeButton?.addEventListener("click", () => {
      const open = modeMenu.hidden;
      modeMenu.hidden = !open;
      modeButton.setAttribute("aria-expanded", String(open));
      modeButton.classList.toggle("is-open", open);
      if (open) {
        const rect = modeButton.getBoundingClientRect();
        modeMenu.style.left = `${Math.max(8, Math.min(rect.left, window.innerWidth - 248))}px`;
        modeMenu.style.bottom = `${window.innerHeight - rect.top + 6}px`;
        modeMenu.querySelector('[aria-checked="true"]')?.focus();
      }
    });
    document.addEventListener("click", (event) => {
      if (!event.target.closest("#sib-mode, #sib-mode-menu")) closeModeMenu();
    });
    modeMenu?.addEventListener("keydown", (event) => {
      if (event.key === "Escape") { closeModeMenu(); modeButton.focus(); }
    });
    modeMenu?.addEventListener("click", async (event) => {
      const option = event.target.closest("[data-permission-mode]");
      if (!option) return;
      const sessionId = Sessions.activeId;
      const mode = option.dataset.permissionMode;
      closeModeMenu();
      modeButton.disabled = true;
      try {
        const response = await fetch(`/api/sessions/${sessionId}/permission_mode`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ permission_mode: mode })
        });
        const data = await response.json();
        if (!response.ok) throw new Error(data.error || "Failed to switch permission mode");
        const session = Sessions.find(sessionId);
        if (session) session.permission_mode = data.permission_mode;
      } catch (error) {
        Modal.toast(error.message);
      } finally {
        Sessions.updateInfoBar(Sessions.find(Sessions.activeId));
      }
    });

    // Send & attach buttons
    const behaviorMenu = $("input-behavior-menu");
    const behaviorToggle = $("input-behavior-toggle");
    behaviorToggle?.addEventListener("click", () => {
      const open = behaviorMenu.hidden;
      behaviorMenu.hidden = !open;
      behaviorToggle.setAttribute("aria-expanded", String(open));
      if (open) behaviorMenu.querySelector('[aria-checked="true"]')?.focus();
    });
    behaviorMenu?.addEventListener("click", event => {
      const option = event.target.closest("[data-input-behavior]");
      if (!option || !WS.ready) return;
      $("input-behavior").value = option.dataset.inputBehavior;
      WS.send({ type: "input_behavior", value: option.dataset.inputBehavior });
      _updateInputBehavior();
      _closeInputBehaviorMenu(true);
    });
    behaviorMenu?.addEventListener("keydown", event => {
      const options = [...behaviorMenu.querySelectorAll("[data-input-behavior]")];
      const index = options.indexOf(document.activeElement);
      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        event.preventDefault();
        options[(index + (event.key === "ArrowDown" ? 1 : options.length - 1)) % options.length]?.focus();
      } else if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        _closeInputBehaviorMenu(true);
      } else if (event.key === "Tab") {
        _closeInputBehaviorMenu();
      }
    });
    document.addEventListener("pointerdown", event => {
      if (!event.target.closest("#input-behavior-control")) _closeInputBehaviorMenu();
    });
    _updateInputBehavior();
    document.getElementById("btn-send").addEventListener("click", _sendMessage);

    if (chatOnly) {
      // Enter-to-send normally lives in SkillAC, which is not initialized in
      // chat-only mode — bind it here so the composer still sends.
      IME.bindEnter($("user-input"), _sendMessage);
    }

    document.getElementById("btn-attach")
      .addEventListener("click", () => document.getElementById("image-file-input").click());

    // Hidden <input type="file"> — triggered by btn-attach.
    document.getElementById("image-file-input").addEventListener("change", (e) => {
      Array.from(e.target.files).forEach(_addAttachmentFile);
      e.target.value = "";
    });

    // The chat column accepts session references and file attachments. The
    // session aside is deliberately excluded so workspace drops keep their
    // own behaviour.
    Composer.bindDropZone({
      zone: document.getElementById("chat-main"),
      input: $("user-input"),
      onFiles: files => files.forEach(_addAttachmentFile),
      onWorkspaceFile: attachWorkspaceFile,
    });

    document.getElementById("user-input").addEventListener("paste", (e) => {
      const items = Array.from(e.clipboardData?.items || []);
      const attachItems = items.filter(it => it.kind === "file");
      if (attachItems.length === 0) return;
      e.preventDefault();
      attachItems.forEach(it => {
        const f = it.getAsFile && it.getAsFile();
        if (f) _addAttachmentFile(f);
      });
    });
  }

  // ── Search bar bindings ────────────────────────────────────────────────
  //
  // All search-related interactions. The search UI lives in the sessions
  // sidebar: a magnifier toggle button, the search panel (q input, type
  // dropdown, date <input>), inline ✕ clear, and "clear all filters" button.
  //
  // Everything uses event delegation because some elements (e.g. the clear
  // buttons) are re-rendered as filter state changes.
  function _sessionSearchShortcutLabel() {
    const uaDataPlatform = navigator.userAgentData && navigator.userAgentData.platform;
    const platform = (uaDataPlatform || navigator.platform || "").toString();
    return /mac/i.test(platform) ? "⌘K" : "Ctrl K";
  }

  function _initSearch() {
    const cmdbarKbd = document.querySelector("#header-cmdbar .cmdbar-kbd");
    if (cmdbarKbd) cmdbarKbd.textContent = _sessionSearchShortcutLabel();

    const typeWrap = document.getElementById("session-search-type");
    if (typeWrap && window.CustomSelect) {
      _searchTypeSelect = window.CustomSelect.init({
        trigger: typeWrap.querySelector(".custom-select-trigger"),
        dropdown: typeWrap.querySelector(".custom-select-dropdown"),
        anchor: typeWrap,
        portal: true,
        onSelect: () => Sessions.commitSearch()
      });
    }

    // Open the palette: top cmdbar button (or the keyboard shortcut, bound below).
    document.addEventListener("click", (e) => {
      if (e.target && e.target.closest("#header-cmdbar")) {
        if (!Sessions.searchOpen) Sessions.toggleSearch();
      }
    });

    // Close button inside palette.
    document.addEventListener("click", (e) => {
      if (e.target && e.target.closest("#btn-session-search-close")) {
        if (Sessions.searchOpen) Sessions.toggleSearch();
      }
    });

    // Click on the dimmed backdrop (outside the palette card) closes it.
    document.addEventListener("click", (e) => {
      if (e.target && e.target.id === "session-search-overlay" && Sessions.searchOpen) {
        Sessions.toggleSearch();
      }
    });

    // ⌘K / Ctrl-K toggles the palette; Esc closes it.
    document.addEventListener("keydown", (e) => {
      if ((e.metaKey || e.ctrlKey) && (e.key === "k" || e.key === "K")) {
        e.preventDefault();
        Sessions.toggleSearch();
      } else if (e.key === "Escape" && Sessions.searchOpen) {
        e.preventDefault();
        Sessions.toggleSearch();
      }
    });

    // Enter key → commit search immediately.
    // Bound on the input directly so IME.bindEnter can attach compositionend
    // to the input itself (Safari needs the timestamp to suppress fake Enters).
    const searchInput = document.getElementById("session-search-q");
    if (searchInput) {
      IME.bindEnter(searchInput, () => Sessions.commitSearch());
    }

    // Inline ✕ button — clear the q input and re-fetch
    document.addEventListener("click", (e) => {
      if (e.target.closest && e.target.closest("#btn-search-q-clear")) {
        const qEl = document.getElementById("session-search-q");
        if (qEl) qEl.value = "";
        Sessions.clearFilter("q");
      }
    });

    // "Clear all filters" button — resets type + date and re-fetches once
    document.addEventListener("click", (e) => {
      if (e.target.closest && e.target.closest("#btn-search-clear-all")) {
        const dateEl = document.getElementById("session-search-date");
        if (_searchTypeSelect) _searchTypeSelect.setValue("");
        if (dateEl) DatePicker.clear(dateEl);
        Sessions.commitSearch();
      }
    });

    // Show/hide inline ✕ + debounced live search as the user types.
    let _searchDebounce = null;
    document.addEventListener("input", (e) => {
      if (e.target && e.target.id === "session-search-q") {
        const btn = document.getElementById("btn-search-q-clear");
        if (btn) btn.hidden = !e.target.value;
        clearTimeout(_searchDebounce);
        _searchDebounce = setTimeout(() => Sessions.commitSearch(), 200);
      }
    });

    // Date picker — commit immediately on change
    document.addEventListener("datepicker:change", (e) => {
      if (e.target && e.target.id === "session-search-date") {
        Sessions.commitSearch();
      }
    });
  }

  // ── Message history bindings ───────────────────────────────────────────
  //
  // Session-scoped interactions inside the chat panel (not tied to a
  // specific session id at bind time — they look up Sessions.activeId
  // dynamically):
  //   - Scroll-to-top on #messages → load older history
  //   - #btn-interrupt             → WS interrupt
  //   - #btn-delete-session        → delete current session (legacy — the
  //     chat-header was removed; the button is now absent in fresh HTML
  //     but kept here in case some brand / template still renders it).
  function _initMessageHistory() {
    // Infinite-scroll older history when the user reaches the top.
    RenderTarget.outer().addEventListener("scroll", (e) => {
      const messages = e.currentTarget;
      if (messages.scrollTop < 80 && Sessions.activeId && Sessions.hasMoreHistory(Sessions.activeId)) {
        Sessions.loadMoreHistory(Sessions.activeId);
      } else if (_isAtBottom(messages) && Sessions.isHistoricalWindow()) {
        Sessions.loadNewerHistory();
      }
    });

    // Interrupt button — tells the backend to stop the current task.
    document.getElementById("btn-interrupt").addEventListener("click", () => {
      WS.send({ type: "interrupt", session_id: Sessions.activeId });
    });

    // Legacy delete button (removed from the chat header long ago). Keep a
    // guarded binding so that custom brand/templates rendering the old
    // element still work. In the default HTML this is a no-op.
    const btnDelete = document.getElementById("btn-delete-session");
    if (btnDelete) {
      btnDelete.addEventListener("click", () => {
        if (Sessions.activeId) Sessions.deleteSession(Sessions.activeId);
      });
    }
  }

  // ── Tool group helpers ─────────────────────────────────────────────────
  //
  // A "tool group" is a collapsible <div class="tool-group"> that contains
  // one .tool-item row per tool_call in a consecutive run of tool calls.
  // While running: expanded (shows each tool + a "running" spinner).
  // When done (assistant_message or complete): collapsed to "⚙ N tools used".

  // Icons for .tool-item rows. Tools with a similar meaning share one icon;
  // tools not listed in TOOL_ICONS (e.g. from extensions) use the default.
  const TOOL_ICON_TERMINAL = '<svg viewBox="85.333 170.667 853.334 682.667" fill="currentColor" aria-hidden="true"><path d="M170.666667 170.666667h682.666666a85.333333 85.333333 0 0 1 85.333334 85.333333v512a85.333333 85.333333 0 0 1-85.333334 85.333333H170.666667a85.333333 85.333333 0 0 1-85.333334-85.333333V256a85.333333 85.333333 0 0 1 85.333334-85.333333z m0 85.333333v512h682.666666V256H170.666667z m341.333333 341.333333h256v85.333334h-256v-85.333334z m-43.306667-103.637333L317.866667 644.565333l-60.330667-60.373333 90.453333-90.453333-90.453333-90.538667L317.866667 342.869333l150.826666 150.826667z"/></svg>';
  const TOOL_ICON_GLOBE = '<svg viewBox="0.9 0.9 22.2 22.2" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="10"/><line x1="2" y1="12" x2="22" y2="12"/><path d="M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10z"/></svg>';
  const TOOL_ICON_WEB_SEARCH = '<svg viewBox="97 108 825 805" fill="currentColor" stroke="currentColor" stroke-width="3" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true"><path d="M653.568 453.12a171.52 171.52 0 0 1 121.92 50.56 170.56 170.56 0 0 1 15.744 224.64l119.296 119.296 0.32 0.448a38.144 38.144 0 0 1-27.2 65.152 37.696 37.696 0 0 1-27.2-11.136l-123.904-123.84a170.048 170.048 0 0 1-200.96-30.72 171.52 171.52 0 0 1-50.56-121.92c0-46.016 18.048-89.28 50.56-121.856a171.52 171.52 0 0 1 121.984-50.624zM481.024 107.968a383.552 383.552 0 0 1 381.504 421.76 232.384 232.384 0 0 0-80.896-95.104 306.048 306.048 0 0 0-66.688-141.44 302.848 302.848 0 0 0-146.112-95.936c29.504 63.36 49.088 130.816 58.688 199.872-26.88 2.688-52.224 10.368-75.2 21.824A614.592 614.592 0 0 0 480.64 193.92a607.36 607.36 0 0 0-75.52 258.816h96.192A225.92 225.92 0 0 0 444.16 529.28h-39.04c2.688 39.488 9.6 77.888 19.136 115.072 3.328 41.6 18.048 81.6 42.56 115.392 4.608 9.6 8.832 19.584 13.824 28.8 1.152-2.304 2.304-5.056 3.392-7.296a229.888 229.888 0 0 0 126.976 70.144 376.192 376.192 0 0 1-130.368 23.36 383.552 383.552 0 0 1-383.424-383.36 383.936 383.936 0 0 1 383.808-383.488z m-304.448 421.76a305.536 305.536 0 0 0 70.144 159.936 302.72 302.72 0 0 0 146.112 95.872A689.728 689.728 0 0 1 328.32 529.728H176.576z m476.608 0c-25.664 0-49.856 9.6-67.84 27.968a96.256 96.256 0 0 0 0 135.808c36.416 36.48 99.264 36.48 135.68 0 18.048-18.368 28.032-42.176 28.032-67.84 0-25.728-9.6-49.92-27.968-67.968a96.128 96.128 0 0 0-67.84-27.968zM392.832 197.248a310.08 310.08 0 0 0-146.112 95.936A305.536 305.536 0 0 0 176.64 453.12h151.68a680.576 680.576 0 0 1 64.448-255.872z"/></svg>';
  const TOOL_ICON_FILE_SEARCH = '<svg viewBox="43 0 934 1024" fill="currentColor" stroke="currentColor" stroke-width="15" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true"><path d="M725.333333 554.666667c-119.466667 0-213.333333 93.866667-213.333333 213.333333s93.866667 213.333333 213.333333 213.333333 213.333333-93.866667 213.333334-213.333333-93.866667-213.333333-213.333334-213.333333z m0 341.333333c-72.533333 0-128-55.466667-128-128s55.466667-128 128-128 128 55.466667 128 128-55.466667 128-128 128z"/><path d="M823.466667 866.133333c17.066667-17.066667 42.666667-17.066667 59.733333 0l81.066667 81.066667c17.066667 17.066667 17.066667 42.666667 0 59.733333-17.066667 17.066667-42.666667 17.066667-59.733334 0l-81.066666-81.066666c-17.066667-17.066667-17.066667-42.666667 0-59.733334z"/><path d="M128 85.333333h682.666667v341.333334h85.333333V85.333333c0-46.933333-38.4-85.333333-85.333333-85.333333H128C81.066667 0 42.666667 38.4 42.666667 85.333333v853.333334c0 46.933333 38.4 85.333333 85.333333 85.333333h294.4v-85.333333H128V85.333333z"/><path d="M469.333333 981.333333c0 25.6-17.066667 42.666667-42.666666 42.666667s-42.666667-17.066667-42.666667-42.666667 17.066667-42.666667 42.666667-42.666666 42.666667 17.066667 42.666666 42.666666zM896 426.666667c0 25.6-17.066667 42.666667-42.666667 42.666666s-42.666667-17.066667-42.666666-42.666666 17.066667-42.666667 42.666666-42.666667 42.666667 17.066667 42.666667 42.666667z"/><path d="M213.333333 256c0-25.6 17.066667-42.666667 42.666667-42.666667h426.666667c25.6 0 42.666667 17.066667 42.666666 42.666667s-17.066667 42.666667-42.666666 42.666667H256c-25.6 0-42.666667-17.066667-42.666667-42.666667zM213.333333 469.333333c0-25.6 17.066667-42.666667 42.666667-42.666666h384c25.6 0 42.666667 17.066667 42.666667 42.666666s-17.066667 42.666667-42.666667 42.666667H256c-25.6 0-42.666667-17.066667-42.666667-42.666667zM213.333333 682.666667c0-25.6 17.066667-42.666667 42.666667-42.666667h128c25.6 0 42.666667 17.066667 42.666667 42.666667s-17.066667 42.666667-42.666667 42.666666H256c-25.6 0-42.666667-17.066667-42.666667-42.666666z"/></svg>';
  const TOOL_ICON_FILE_READ = '<svg viewBox="68 120 888 784" fill="currentColor" stroke="currentColor" stroke-width="16" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true"><path fill-rule="evenodd" d="M925 578L98 578 91 576 84 573 73 562 68 549 68 536 70 529 75 520 85 511 95 507 159 506 159 268 161 249 165 232 169 220 180 197 196 175 208 162 218 153 237 140 253 132 276 124 298 120 622 120 641 121 673 130 690 138 711 152 720 160 736 177 827 279 839 295 845 305 854 325 860 343 863 361 864 506 928 507 934 509 942 514 950 523 955 533 956 549 950 562 939 573 925 578ZM792 506L791 430 683 430 663 426 647 420 634 414 625 408 615 400 603 388 594 376 588 367 581 351 576 337 574 323 573 192 301 193 282 198 273 203 262 210 250 223 244 230 238 243 234 255 232 267 232 506 792 506ZM788 357L785 346 776 330 680 221 670 212 662 206 646 198 646 315 649 327 656 339 669 350 678 355 685 357 788 357ZM713 904L308 904 282 900 256 892 233 881 213 866 196 849 188 839 180 826 172 810 165 791 160 764 159 687 162 676 166 669 175 660 181 656 189 654 197 653 209 656 216 660 223 666 229 676 232 686 232 757 234 769 237 779 246 795 258 810 273 820 283 826 291 828 307 831 717 831 734 828 753 819 763 812 772 802 780 791 787 777 790 764 792 750 792 683 794 677 798 668 810 658 821 654 830 653 844 657 849 660 858 670 864 684 864 760 862 772 858 790 851 811 844 825 834 841 824 852 807 868 791 880 773 890 751 898 730 902 713 904Z"/></svg>';
  const TOOL_ICON_EDIT = '<svg viewBox="2 1.9 20 19.1" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 20h9"/><path d="M16.5 3.5a2.12 2.12 0 0 1 3 3L7 19l-4 1 1-4Z"/></svg>';
  const TOOL_ICON_SKILL = '<svg viewBox="72 72 880 880" fill="currentColor" stroke="currentColor" stroke-width="13" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true"><path fill-rule="evenodd" d="M233 952L211 952 194 948 184 945 168 937 150 923 100 873 86 855 78 839 74 824 72 812 72 790 75 773 79 761 88 745 96 734 300 529 300 526 294 510 287 483 281 447 279 421 279 395 281 369 287 334 298 295 310 267 320 247 331 227 350 200 372 175 396 152 421 133 447 116 469 104 494 94 524 84 556 76 586 72 645 72 675 76 707 84 737 94 765 106 774 115 779 123 781 129 782 143 777 157 774 161 612 323 604 337 602 345 600 359 602 377 604 385 610 396 621 408 629 414 644 421 660 424 675 422 686 419 694 415 703 408 862 250 869 245 881 242 894 242 900 244 908 249 917 259 926 277 938 312 943 329 948 357 951 379 952 427 950 449 946 471 938 506 932 524 923 545 914 565 901 587 887 607 868 631 846 654 823 674 799 690 773 706 751 716 724 727 694 736 667 741 637 744 610 745 585 744 555 740 526 733 495 723 294 924 283 933 265 943 251 948 233 952ZM228 877L234 875 241 870 463 648 467 646 480 641 493 641 501 644 525 654 549 662 574 667 598 670 640 669 660 666 684 661 709 653 726 646 755 630 775 616 793 601 808 585 820 571 839 545 852 521 862 497 868 479 874 452 877 422 877 393 874 368 870 348 751 466 736 477 717 487 701 493 690 496 668 498 643 497 624 493 614 490 594 480 574 466 557 449 543 429 534 411 529 395 526 381 525 355 527 337 530 323 536 306 543 293 554 276 564 265 675 153 660 150 640 147 599 146 579 148 555 153 519 164 503 171 479 184 463 195 444 210 417 237 402 255 393 269 377 299 365 331 360 349 356 370 354 401 355 435 360 465 368 493 381 525 382 530 383 539 380 551 375 560 154 781 149 788 147 793 146 806 148 813 153 820 203 870 208 874 215 876 228 877Z"/></svg>';
  const TOOL_ICON_TODO = '<svg viewBox="1.25 2.25 12.5 11.5" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="3" cy="4" r="1"/><path d="M6 4h7"/><circle cx="3" cy="8" r="1"/><path d="M6 8h7"/><circle cx="3" cy="12" r="1"/><path d="M6 12h7"/></svg>';
  const TOOL_ICON_TRASH = '<svg viewBox="2 2 20 21" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="3 6 5 6 21 6"/><path d="M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6"/><path d="M10 11v6"/><path d="M14 11v6"/><path d="M9 6V4a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v2"/></svg>';
  const TOOL_ICON_DEFAULT = '<svg viewBox="3.1 2.5 18.8 19" fill="none" stroke="currentColor" stroke-width="1.88" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="3"/><path d="M19 12a7 7 0 0 0-.1-1l2-1.5-2-3.5-2.4 1a7 7 0 0 0-1.7-1l-.3-2.5h-4l-.3 2.5a7 7 0 0 0-1.7 1l-2.4-1-2 3.5 2 1.5a7 7 0 0 0 0 2l-2 1.5 2 3.5 2.4-1a7 7 0 0 0 1.7 1l.3 2.5h4l.3-2.5a7 7 0 0 0 1.7-1l2.4 1 2-3.5-2-1.5a7 7 0 0 0 .1-1z"/></svg>';
  const TOOL_ICONS = {
    terminal:      TOOL_ICON_TERMINAL,
    browser:       TOOL_ICON_GLOBE,
    web_search:    TOOL_ICON_WEB_SEARCH,
    web_fetch:     TOOL_ICON_WEB_SEARCH,
    glob:          TOOL_ICON_FILE_SEARCH,
    grep:          TOOL_ICON_FILE_SEARCH,
    file_reader:   TOOL_ICON_FILE_READ,
    write:         TOOL_ICON_EDIT,
    edit:          TOOL_ICON_EDIT,
    invoke_skill:  TOOL_ICON_SKILL,
    todo_manager:  TOOL_ICON_TODO,
    trash_manager: TOOL_ICON_TRASH,
  };

  // Build one .tool-item row element.
  function _makeToolItem(name, args, summary) {
    const item = document.createElement("div");
    item.className = "tool-item";

    const argsJson = _formatToolArgs(args);
    if (argsJson) item.dataset.argsJson = argsJson;
    if (name) item.dataset.toolName = String(name);

    const argSummary = summary || _summariseArgs(name, args);

    const icon = TOOL_ICONS[name] || TOOL_ICON_DEFAULT;
    const label = summary
      ? `<span class="tool-item-name">${icon}${escapeHtml(summary)}</span>`
      : `<span class="tool-item-name">${icon}${escapeHtml(name)}</span>` +
        (argSummary ? `<span class="tool-item-arg">${escapeHtml(argSummary)}</span>` : "");

    const expandable = !!argsJson;
    const headerCls = expandable ? "tool-item-header tool-item-expandable" : "tool-item-header";

    item.innerHTML =
      `<div class="${headerCls}">` +
        label +
        `<span class="tool-item-status running">…</span>` +
      `</div>` +
      `<div class="tool-item-details" style="display:none"></div>` +
      `<div class="tool-item-diff" style="display:none"></div>` +
      `<pre class="tool-item-stdout" style="display:none"></pre>`;
    _ensureCopyDelegation();
    return item;
  }

  function _lineDiff(oldText, newText) {
    const a = String(oldText || "").split("\n");
    const b = String(newText || "").split("\n");
    const m = a.length, n = b.length;
    const lcs = Array.from({ length: m + 1 }, () => new Uint32Array(n + 1));
    for (let i = m - 1; i >= 0; i--) {
      for (let j = n - 1; j >= 0; j--) {
        lcs[i][j] = a[i] === b[j] ? lcs[i+1][j+1] + 1 : Math.max(lcs[i+1][j], lcs[i][j+1]);
      }
    }
    const ops = [];
    let i = 0, j = 0;
    while (i < m && j < n) {
      if (a[i] === b[j]) { ops.push({ kind: "ctx", text: a[i] }); i++; j++; }
      else if (lcs[i+1][j] >= lcs[i][j+1]) { ops.push({ kind: "del", text: a[i] }); i++; }
      else { ops.push({ kind: "add", text: b[j] }); j++; }
    }
    while (i < m) { ops.push({ kind: "del", text: a[i++] }); }
    while (j < n) { ops.push({ kind: "add", text: b[j++] }); }
    return ops;
  }

  function _trimDiffContext(ops, ctxLines = 3) {
    const keep = new Array(ops.length).fill(false);
    for (let i = 0; i < ops.length; i++) {
      if (ops[i].kind !== "ctx") {
        for (let k = Math.max(0, i - ctxLines); k <= Math.min(ops.length - 1, i + ctxLines); k++) keep[k] = true;
      }
    }
    const out = [];
    let skipped = 0;
    for (let i = 0; i < ops.length; i++) {
      if (keep[i]) {
        if (skipped > 0) { out.push({ kind: "hunk", text: `@@ ${skipped} unchanged lines @@` }); skipped = 0; }
        out.push(ops[i]);
      } else {
        skipped++;
      }
    }
    return out;
  }

  function _renderEditWriteDiff(item, name, args) {
    if (!item || !args || typeof args !== "object") return;
    let oldText = "", newText = "";
    if (name === "edit") {
      oldText = args.old_string || args["old_string"] || "";
      newText = args.new_string || args["new_string"] || "";
    } else if (name === "write") {
      oldText = "";
      newText = args.content || args["content"] || "";
    } else {
      return;
    }
    if (!oldText && !newText) return;

    const diffEl = item.querySelector(".tool-item-diff");
    if (!diffEl || diffEl.dataset.filled === "1") return;

    const ops = _trimDiffContext(_lineDiff(oldText, newText), 3);
    if (!ops.length) return;

    const MAX = 50;
    const truncated = ops.length > MAX;
    const shown = truncated ? ops.slice(0, MAX) : ops;
    const prefix = (k) => k === "add" ? "+" : k === "del" ? "-" : k === "hunk" ? "" : " ";
    let html = shown.map(o => `<div class="diff-line diff-${o.kind}">${escapeHtml(prefix(o.kind) + o.text)}</div>`).join("");
    if (truncated) {
      html += `<div class="diff-line diff-more">… ${ops.length - MAX} more lines hidden</div>`;
    }
    diffEl.innerHTML = html;
    diffEl.style.display = "";
    diffEl.dataset.filled = "1";
  }

  function _toggleToolItemDetails(item) {
    if (!item) return;
    const details = item.querySelector(".tool-item-details");
    const stdout  = item.querySelector(".tool-item-stdout");
    // Determine current expanded state: either details or stdout is visible
    const detailsVisible = details && details.style.display !== "none";
    const stdoutVisible  = stdout  && stdout.style.display  !== "none";
    const isExpanded = detailsVisible || stdoutVisible;

    if (!isExpanded) {
      if (details) {
        if (!details.dataset.filled) {
          const json = item.dataset.argsJson || "";
          details.textContent = json;
          details.dataset.filled = "1";
        }
        if (item.dataset.argsJson) details.style.display = "";
      }
      if (stdout && stdout.innerHTML.trim()) stdout.style.display = "";
      item.classList.add("expanded");
    } else {
      if (details) details.style.display = "none";
      if (stdout)  stdout.style.display  = "none";
      item.classList.remove("expanded");
    }
  }

  // Pretty-print tool args as a JSON string, or empty string if unavailable.
  function _formatToolArgs(args) {
    if (args == null) return "";
    if (typeof args === "string") return args;
    try { return JSON.stringify(args, null, 2); } catch (_) { return ""; }
  }

  // Convert ANSI escape codes to HTML spans with color classes.
  // Handles the common SGR codes used by shell scripts (colors + reset).
  function _ansiToHtml(text) {
    const ANSI_COLORS = {
      "30": "ansi-black",   "31": "ansi-red",     "32": "ansi-green",
      "33": "ansi-yellow",  "34": "ansi-blue",     "35": "ansi-magenta",
      "36": "ansi-cyan",    "37": "ansi-white",
      "1;31": "ansi-bold ansi-red",   "1;32": "ansi-bold ansi-green",
      "1;33": "ansi-bold ansi-yellow","1;34": "ansi-bold ansi-blue",
      "0;31": "ansi-red",   "0;32": "ansi-green",
      "0;33": "ansi-yellow","0;34": "ansi-blue",
    };
    let result = "";
    let open = false;
    // Split on ESC[ sequences
    const parts = text.split(/\x1b\[([0-9;]*)m/);
    for (let i = 0; i < parts.length; i++) {
      if (i % 2 === 0) {
        // Plain text — escape HTML
        result += parts[i].replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;");
      } else {
        // Code
        const code = parts[i];
        if (open) { result += "</span>"; open = false; }
        if (code === "0" || code === "") {
          // reset — already closed above
        } else {
          const cls = ANSI_COLORS[code];
          if (cls) { result += `<span class="${cls}">`; open = true; }
        }
      }
    }
    if (open) result += "</span>";
    return result;
  }

  const SEARCH_CARD_PREVIEW = 3;
  const SEARCH_CARD_ICON =
    `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" ` +
    `stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">` +
    `<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/></svg>`;

  function _searchResultHost(url) {
    try { return new URL(url).hostname.replace(/^www\./, ""); } catch (_) { return url || ""; }
  }

  // Build the standalone result card for a web_search ui payload.
  function _buildSearchCard(payload) {
    const card = document.createElement("div");
    card.className = "search-card";

    const count = payload.error
      ? ""
      : `<span class="search-card-count">${escapeHtml(I18n.t("chat.search.count", { count: payload.count || 0 }))}</span>`;
    const head =
      `<div class="search-card-head">` +
        `<span class="search-card-icon">${SEARCH_CARD_ICON}</span>` +
        `<span class="search-card-verb">${escapeHtml(I18n.t("chat.search.verb"))}</span>` +
        `<span class="search-card-query">\u201c${escapeHtml(payload.query || "")}\u201d</span>` +
        count +
      `</div>`;

    if (payload.error) {
      card.innerHTML = head + `<div class="search-card-error">${escapeHtml(payload.error)}</div>`;
      return card;
    }

    const items = Array.isArray(payload.results) ? payload.results : [];
    const rows = items.map((item, index) => {
      const title   = escapeHtml(item.title || item.url || `Result ${index + 1}`);
      const snippet = item.snippet ? `<span class="search-card-snippet">${escapeHtml(item.snippet)}</span>` : "";
      return `<a class="search-card-item" href="${escapeHtml(item.url || "")}" target="_blank" rel="noopener noreferrer">` +
        `<span class="search-card-row">` +
          `<span class="search-card-title">${title}</span>` +
          `<span class="search-card-host">${escapeHtml(_searchResultHost(item.url))}</span>` +
        `</span>` +
        snippet +
        `</a>`;
    }).join("");

    const more = items.length > SEARCH_CARD_PREVIEW
      ? `<button type="button" class="search-card-more" data-total="${items.length}">` +
        `${escapeHtml(I18n.t("chat.search.showAll", { count: items.length }))}</button>`
      : "";
    if (more) card.classList.add("is-collapsed");
    const provider = payload.provider
      ? `<span class="search-card-provider">${escapeHtml(payload.provider)}</span>`
      : "";
    const foot = more || provider ? `<div class="search-card-foot">${more}${provider}</div>` : "";

    card.innerHTML = head + `<div class="search-card-body">${rows}</div>` + foot;
    return card;
  }

  function _fillMarkdownMessage(el, content, createdAt, barHost) {
    el.dataset.raw = content || "";
    el.innerHTML = _renderMarkdown(content || "");
    _appendAssistantActionBar(barHost || el, createdAt);
    _enhanceTaskItems(el, content || "");
  }

  // Tools opt in through the existing structured UI result. Keep documents
  // outside collapsed execution groups in both live and replay paths.
  function _isPromotedToolResult(ui) {
    return ui && (ui.type === "web_search" || (ui.type === "markdown" && typeof ui.content === "string" && ui.content.trim()));
  }

  function _promoteToolResult(container, ui) {
    if (!container || !ui) return;
    if (ui.type === "web_search") {
      container.appendChild(_buildSearchCard(ui));
    } else if (ui.type === "markdown") {
      const doc = document.createElement("div");
      doc.className = "msg msg-assistant tool-result-document";
      _fillMarkdownMessage(doc, ui.content);
      container.appendChild(doc);
    }
  }

  // Produce a short one-line summary of tool arguments for the compact view.
  function _summariseArgs(toolName, args) {
    if (!args || typeof args !== "object") return String(args || "");
    // Pick the most informative single field as a short summary
    const pick = args.path || args.command || args.query || args.url ||
                 args.task || args.content || args.question || args.message;
    if (pick) return String(pick).slice(0, 80);
    // Fallback: first string value
    const first = Object.values(args).find(v => typeof v === "string");
    return first ? first.slice(0, 80) : "";
  }

  // Create a new tool group element (collapsed header + empty body).
  function _makeToolGroup() {
    const group = document.createElement("div");
    group.className = "tool-group expanded";

    const header = document.createElement("div");
    header.className = "tool-group-header";
    // Header is hidden until the group has ≥ 2 tool calls.
    // When there is only one tool call, the single .tool-item renders
    // directly (no redundant "1 tool(s) used" label above it).
    header.style.display = "none";
    header.innerHTML =
      `<span class="tool-group-arrow"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="m9 18 6-6-6-6"/></svg></span>` +
      `<span class="tool-group-label"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/></svg><span class="tg-count">0</span><span data-i18n="chat.toolsUsed">${escapeHtml(I18n.t("chat.toolsUsed"))}</span></span>`;
    header.addEventListener("click", () => {
      group.classList.toggle("expanded");
    });

    const body = document.createElement("div");
    body.className = "tool-group-body";

    group.appendChild(header);
    group.appendChild(body);
    return group;
  }

  // Add a tool_call to a group; returns the new .tool-item element.
  function _addToolCallToGroup(group, name, args, summary) {
    const body   = group.querySelector(".tool-group-body");
    const header = group.querySelector(".tool-group-header");
    const count  = group.querySelector(".tg-count");
    const item   = _makeToolItem(name, args, summary);
    body.appendChild(item);
    const n = body.children.length;
    count.textContent = n;
    // Reveal the header once there are 2 or more tool calls
    if (n >= 2 && header.style.display === "none") header.style.display = "";
    return item;
  }

  // Mark the last tool-item in a group as done (update status indicator).
  // collapsed: true → keep stdout hidden (history mode); false → show immediately (live mode).
  function _completeLastToolItem(group, result, opts = {}) {
    const body  = group.querySelector(".tool-group-body");
    const items = body.querySelectorAll(".tool-item");
    if (!items.length) return;
    _completeToolItem(items[items.length - 1], result, opts);
  }

  // Mark a specific tool-item element as done (update status + render result).
  function _completeToolItem(last, result, { collapsed = false, ui = null } = {}) {
    if (!last) return;
    const status = last.querySelector(".tool-item-status");
    if (status) {
      status.className = "tool-item-status ok";
      status.textContent = "✓";
    }
    const toolName = last.dataset.toolName || "";
    if (toolName === "edit" || toolName === "write") {
      let parsedArgs = null;
      try { parsedArgs = JSON.parse(last.dataset.argsJson || "null"); } catch (_) {}
      if (parsedArgs) _renderEditWriteDiff(last, toolName, parsedArgs);
    }
    const stdout = last.querySelector(".tool-item-stdout");
    if (stdout) {
      const existing = stdout.textContent.trim();
      // Search results render as their own card, so the raw JSON stays out of stdout.
      const promoted = _isPromotedToolResult(ui);
      const resultStr = (result == null) ? "" : String(result).trim();
      if (!existing && !promoted && resultStr) {
        stdout.innerHTML = _ansiToHtml(resultStr);
      }
      const hasContent = !!stdout.textContent.trim();
      if (hasContent) {
        // Collapse stdout once the command finishes; header click re-expands.
        stdout.style.display = "none";
        last.classList.remove("expanded");
        const header = last.querySelector(".tool-item-header");
        if (header && !header.classList.contains("tool-item-expandable")) {
          header.classList.add("tool-item-expandable");
        }
      } else {
        stdout.style.display = "none";
      }
    }
  }

  // Collapse a tool group (called when AI responds or task finishes).
  // When a group has only one tool call and no visible header, the body stays
  // "expanded" so the single tool item remains visible after collapse.
  function _collapseToolGroup(group) {
    const body = group.querySelector(".tool-group-body");
    const n    = body ? body.children.length : 0;
    // Only hide the body (collapse) when there are multiple tools with a visible header.
    // A single-tool group has no header, so we keep its body visible forever.
    if (n > 1) group.classList.remove("expanded");
  }

  // Anchor for a replayed subagent card: the outer container, mirroring the
  // live _phaseHost() which now sits phase cards at the top level rather than
  // nested inside the spawning tool item.
  function _historyPhaseHost(historyCtx, container) {
    return container;
  }

  // Render a single history event into a target container.
  // Reuses the same display logic as the live WS handler.
  // historyGroup: optional { group } state object shared across events in a round
  // (so consecutive tool_calls get grouped, and tool_results match up).
  function _renderHistoryEvent(ev, outerContainer, historyCtx) {
    // historyCtx = { group: DOMElement|null, lastItem: DOMElement|null }
    if (!historyCtx) historyCtx = { group: null, lastItem: null };

    // While replaying a subagent transcript, events belong inside its card.
    const container = historyCtx.container || outerContainer;

    // Custom extension events replayed from history. The host draws nothing;
    // forwarding them to the ext bus lets an extension panel rebuild the state
    // it had built from the live events before the reload.
    if (typeof ev.type === "string" && ev.type.startsWith("ext.")) {
      if (window.Clacky && Clacky.ext) {
        const sid = ev.session_id;
        Clacky.ext.emit(ev.type, { sessionId: sid, ...ev, replayed: true });
      }
      return;
    }

    switch (ev.type) {
      case "error": {
        if (historyCtx.group) { _collapseToolGroup(historyCtx.group); historyCtx.group = null; historyCtx.lastItem = null; }
        window.renderErrorEvent(ev, container);
        break;
      }
      case "history_user_message": {
        // Replayed user messages close the previous round exactly like live
        // ones (ws-dispatcher mirrors those), so panels that rebuilt per-round
        // state from the replayed ext.* events can drop it again.
        if (window.Clacky && Clacky.ext && ev.session_id) {
          Clacky.ext.emit("session:user-message", { sessionId: ev.session_id, session_id: ev.session_id, replayed: true });
        }
        // Collapse any open tool group from the previous round
        if (historyCtx.group) { _collapseToolGroup(historyCtx.group); historyCtx.group = null; historyCtx.lastItem = null; }
        // A new round can never continue a subagent card from the previous one.
        historyCtx.container = null;
        historyCtx.phaseStack = null;
        const el = document.createElement("div");
        el.className = "msg msg-user";
        // Render image thumbnails and PDF badges (if any) followed by the text content
        el.innerHTML = _buildUserBubbleHtml(ev);
        if (ev.created_at) el.dataset.createdAt = ev.created_at;
        if (ev.round_id) el.dataset.roundId = ev.round_id;
        if (ev.task_id) el.dataset.taskId = ev.task_id;
        // Messages archived into a compressed chunk can't be edited (the backend
        // truncate keys off the active in-memory history). Flag them so the edit
        // affordance stays hidden.
        if (ev.editable === false) el.dataset.editable = "false";
        const wrap = document.createElement("div");
        wrap.className = "msg-user-wrap";
        wrap.appendChild(el);
        _appendMsgTime(_appendUserActionBar(el, wrap), ev.created_at);
        outerContainer.appendChild(wrap);
        break;
      }

      case "assistant_message": {
        // Collapse tool group before assistant reply
        if (historyCtx.group) { _collapseToolGroup(historyCtx.group); historyCtx.group = null; historyCtx.lastItem = null; }
        const wrap = document.createElement("div");
        wrap.className = "msg-assistant-wrap";
        const el = document.createElement("div");
        el.className = "msg msg-assistant";
        if (ev.created_at) el.dataset.createdAt = ev.created_at;
        wrap.appendChild(el);
        _fillMarkdownMessage(el, ev.content, ev.created_at, wrap);
        container.appendChild(wrap);
        break;
      }

      case "tool_call": {
        // Start or reuse tool group
        if (!historyCtx.group) {
          historyCtx.group = _makeToolGroup();
          container.appendChild(historyCtx.group);
        }
        historyCtx.lastItem = _addToolCallToGroup(historyCtx.group, ev.name, ev.args, ev.summary);
        break;
      }

      case "tool_result": {
        if (historyCtx.group && historyCtx.lastItem) {
          // Replay emits all calls of a round before their results, so pair results in call order.
          const running = historyCtx.group.querySelector(".tool-item-status.running");
          const item = (running && running.closest(".tool-item")) || historyCtx.lastItem;
          const status = item.querySelector(".tool-item-status");
          if (status) { status.className = "tool-item-status ok"; status.textContent = "✓"; }
          const toolName = item.dataset.toolName || "";
          if (toolName === "edit" || toolName === "write") {
            let parsedArgs = null;
            try { parsedArgs = JSON.parse(item.dataset.argsJson || "null"); } catch (_) {}
            if (parsedArgs) _renderEditWriteDiff(item, toolName, parsedArgs);
          }
          const stdout = item.querySelector(".tool-item-stdout");
          if (stdout) {
            const ui = ev.ui;
            const promoted = _isPromotedToolResult(ui);
            const resultStr = (ev.result == null) ? "" : String(ev.result).trim();
            if (promoted) {
              stdout.style.display = "none";
            } else if (resultStr && !stdout.textContent.trim()) {
              stdout.innerHTML = _ansiToHtml(resultStr);
              const header = item.querySelector(".tool-item-header");
              if (header && !header.classList.contains("tool-item-expandable")) header.classList.add("tool-item-expandable");
            } else if (!resultStr && !stdout.textContent.trim()) {
              stdout.style.display = "none";
            }
          }
          if (_isPromotedToolResult(ev.ui)) {
            _collapseToolGroup(historyCtx.group);
            historyCtx.group = null;
            historyCtx.lastItem = null;
            _promoteToolResult(container, ev.ui);
          }
        }
        break;
      }

      case "subagent_start": {
        // Rebuild the same nested card the live phase_start path draws, so a
        // reload looks identical to what the user watched happen.
        const host = _historyPhaseHost(historyCtx, container);

        const card = document.createElement("details");
        card.className = "msg-phase";
        card.dataset.phaseKind = "fanout_subagent";

        const summary = document.createElement("summary");
        summary.className = "msg-phase-summary";
        const label = ev.skill || "Subagent";
        const bits = [];
        if (ev.iterations) bits.push(`${ev.iterations} iter`);
        if (ev.cost_usd) {
          const symbol = typeof Billing !== "undefined" ? Billing.getCurrencySymbol() : "$";
          const cost = typeof Billing !== "undefined" ? Billing.convertCost(Number(ev.cost_usd)) : Number(ev.cost_usd);
          bits.push(`${symbol}${cost.toFixed(4)}`);
        }
        const meta = bits.length ? ` ✓ ${bits.join(" · ")}` : " ✓";
        summary.innerHTML =
          `<span class="msg-phase-icon">🤖</span>` +
          `<span class="msg-phase-label">${escapeHtml(label)}</span>` +
          `<span class="msg-phase-status">${escapeHtml(meta)}</span>`;
        card.appendChild(summary);

        const body = document.createElement("div");
        body.className = "msg-phase-body";
        card.appendChild(body);
        host.appendChild(card);

        // Nested events render into the card body, with their own tool grouping
        // so a subagent's tool calls do not merge into the parent's group.
        historyCtx.phaseStack = historyCtx.phaseStack || [];
        historyCtx.phaseStack.push({
          container: historyCtx.container || null,
          group: historyCtx.group,
          lastItem: historyCtx.lastItem,
        });
        historyCtx.container = body;
        historyCtx.group     = null;
        historyCtx.lastItem  = null;
        break;
      }

      case "subagent_end": {
        const stack = historyCtx.phaseStack;
        if (!stack || stack.length === 0) break;
        if (historyCtx.group) _collapseToolGroup(historyCtx.group);
        const prev = stack.pop();
        historyCtx.container = prev.container;
        historyCtx.group     = prev.group;
        historyCtx.lastItem  = prev.lastItem;
        break;
      }

      case "token_usage": {
        Sessions.appendTokenUsage(ev, container, historyCtx.lastItem);
        break;
      }

      case "request_feedback": {
        // Collapse any open tool group
        if (historyCtx.group) { _collapseToolGroup(historyCtx.group); historyCtx.group = null; historyCtx.lastItem = null; }

        const rfContext = ev.context || "";
        const rfList = _normalizeFeedbackQuestions(ev.questions, ev.question, ev.options);
        if (rfList.length === 0) break;

        container.appendChild(_buildFeedbackCard(rfList, rfContext, ev._answered || null));
        break;
      }

      default:
        return; // skip unknown types
    }
  }

  // Write stdout lines into a .tool-item's stdout area, showing it if hidden.
  // Shared by appendToolStdout (live) and _flushPendingStdout (deferred).
  function _applyStdoutToItem(toolItem, lines) {
    const stdout = toolItem.querySelector(".tool-item-stdout");
    if (!stdout) return;
    stdout.innerHTML += lines.map(_ansiToHtml).join("");
    if (stdout.style.display === "none") stdout.style.display = "";
    const header = toolItem.querySelector(".tool-item-header");
    if (header && !header.classList.contains("tool-item-expandable")) {
      header.classList.add("tool-item-expandable");
    }
    stdout.scrollTop = stdout.scrollHeight;
    const messages = RenderTarget.outer();
    _scrollToBottomIfNeeded(messages);
  }

  // Flush any stdout lines buffered while history was still loading.
  // Called from _fetchHistory right after the DOM fragment is inserted.
  function _flushPendingStdout() {
    if (!_pendingStdoutLines || _pendingStdoutLines.length === 0) return;
    const lines = _pendingStdoutLines;
    _pendingStdoutLines = null;

    const messages = RenderTarget.outer();
    if (!messages) return;
    const items = messages.querySelectorAll(".tool-item");
    if (items.length === 0) return;
    const toolItem = items[items.length - 1];
    _applyStdoutToItem(toolItem, lines);
  }

  // Fetch one page of history and insert into #messages or cache.
  // before=null means most recent page; prepend=true for scroll-up load.
  async function _fetchHistory(id, before = null, prepend = false, options = {}) {
    const state = _historyState[id] || (_historyState[id] = { hasMore: true, loading: false });
    if (state.loading && !options.replace) return false;
    state.controller?.abort();
    const controller = new AbortController();
    state.controller = controller;
    const wasHistorical = !!state.hasAfter;
    const liveRevision = state.liveRevision || 0;
    if (options.around) state.hasAfter = true;
    if (options.replace) state.replacing = true;
    state.loading = true;
    let succeeded = false;

    try {
      const params = new URLSearchParams({ limit: 30, window: 1 });
      if (before) params.set("before_id", before);
      if (options.around) params.set("around", options.around);
      if (options.after) params.set("after_id", options.after);

      const res = await fetch(`/api/sessions/${id}/messages?${params}`, { signal: controller.signal });
      if (id !== _activeId || _historyState[id] !== state || state.controller !== controller) return false;
      if (!res.ok) {
        if (res.status === 409) window.ChatNavigator?.refresh();
        if (id === _activeId) {
          let reason = "";
          try { const d = await res.json(); reason = d.error || ""; } catch {}
          const suffix = reason ? `: ${reason}` : "";
          Sessions.appendMsg("info", `${I18n.t("chat.history_load_failed")} (${res.status}${suffix})`);
        }
        return false;
      }
      const data = await res.json();
      if (id !== _activeId || _historyState[id] !== state || state.controller !== controller) return false;

      if (!options.after) {
        state.hasMore = !!data.has_more;
        state.beforeCursor = data.before_cursor;
      }
      if (!prepend) {
        state.hasAfter = !!data.has_after;
        state.afterCursor = data.after_cursor;
      }
      if (options.replace) {
        window._closeAllPhases?.("incomplete");
        Sessions.collapseToolGroup();
        if (typeof QuoteSelect !== "undefined") QuoteSelect.dismiss();
        RenderTarget.outer().replaceChildren();
        delete _renderedCreatedAt[id];
      }

      const events = data.events || [];
      let lastRoundError = null;

      // Pre-scan: a feedback card stays open only while nothing follows it.
      // A user message means it was answered; any later agent activity means
      // the agent decided on its own (auto-approve timeout, interrupt, error).
      {
        const agentActs = ["assistant_message", "tool_call", "request_feedback", "subagent_start", "error"];
        let lastFeedbackIdx = -1;
        events.forEach((ev, i) => {
          if (ev.type === "history_user_message") lastRoundError = null;
          if (ev.type === "error") lastRoundError = ev;
          if (lastFeedbackIdx >= 0 && (ev.type === "history_user_message" || agentActs.includes(ev.type))) {
            events[lastFeedbackIdx]._answered = ev.type === "history_user_message" ? "chat.feedback_answered" : "chat.feedback_timeout";
            lastFeedbackIdx = -1;
          }
          if (ev.type === "request_feedback") { ev._answered = data.has_after ? "chat.feedback_answered" : null; lastFeedbackIdx = i; }
        });
      }

      // Dedup by created_at: skip rounds already rendered (e.g. arrived via live WS)
      const dedup = _renderedCreatedAt[id] || (_renderedCreatedAt[id] = new Set());
      const frag  = document.createDocumentFragment();
      // The unresolved latest error uses the live card (with actions) below.
      const currentError = !prepend && !data.has_after && _sessions.find(s => s.id === id)?.status === "error" ? lastRoundError : null;

      let currentCreatedAt = null;
      let skipRound        = false;
      // Shared context for tool grouping across a page of history events
      const historyCtx     = { group: null, lastItem: null };

      events.forEach(ev => {
        if (ev.type === "history_user_message") {
          currentCreatedAt = ev.round_id || ev.created_at;
          skipRound = currentCreatedAt && (dedup.has(currentCreatedAt) || (ev.editable !== false && dedup.has(ev.created_at)));
          if (!skipRound && currentCreatedAt) dedup.add(currentCreatedAt);
        }
        if (!skipRound && ev !== currentError) _renderHistoryEvent(ev, frag, historyCtx);
      });

      // Collapse any tool group still open at end of page
      if (historyCtx.group) _collapseToolGroup(historyCtx.group);

      // Insert into the outer message stream (history never lands inside an active phase card).
      if (id === _activeId) {
        const messages = RenderTarget.outer();
        if (prepend && messages.firstChild) {
          const scrollBefore = messages.scrollHeight - messages.scrollTop;
          messages.insertBefore(frag, messages.firstChild);
          messages.scrollTop = messages.scrollHeight - scrollBefore;
        } else {
          // Initial load or append: scroll to bottom (user just opened session or sent message)
          // If a progress indicator is already visible (attached instantly on session switch),
          // insert history above it so the progress element stays at the bottom.
          const pState = Sessions._sessionProgress[id];
          const existingProgressEl = pState && pState.el;
          if (existingProgressEl && existingProgressEl.parentNode === messages) {
            messages.insertBefore(frag, existingProgressEl);
          } else {
            messages.appendChild(frag);
          }
          if (options.around) {
            messages.scrollTop = 0;
            _userScrolledUp = true;
          } else if (!options.after) {
            messages.scrollTop = messages.scrollHeight;
            _userScrolledUp = false;
          }
          // Flush any tool_stdout lines that arrived via WS before this history
          // fetch completed (race condition on session switch).
          if (!prepend && !state.hasAfter) _flushPendingStdout();
        }

        _refreshFeedbackStatus();

        // If no more history remains, insert a "beginning of conversation" marker at the top.
        // Remove any existing marker first to avoid duplicates.
        messages.querySelector(".history-start-marker")?.remove();
        _refreshEditButtons(messages);
        if (!state.hasMore) {
          const marker = document.createElement("div");
          marker.className = "history-start-marker";
          marker.textContent = I18n.t("chat.history_start");
          messages.insertBefore(marker, messages.firstChild);
        }

        // Restore transient UI state based on session status after initial load
        // (not prepend, which is scroll-up pagination — no need to re-restore then)
        if (!prepend && !state.hasAfter) {
          if (_unseenSummary?.id === id) {
            Sessions.appendCompleteSummary(_unseenSummary.ev);
            _unseenSummary = null;
          }
          const session = _sessions.find(s => s.id === id);
          if (session) {
            if (session.status === "running") {
              // Progress UI is already attached (done eagerly in Router._apply).
              // The backend's replay_live_state event will arrive shortly and call
              // showProgress() with the authoritative started_at, which is the
              // single source of truth for first-visit sessions (no cached state).
            } else if (session.status === "error" && session.error) {
              if (window.renderErrorEvent) {
                window.renderErrorEvent({
                  code: session.error_code,
                  message: session.error,
                  top_up_url: session.top_up_url,
                  raw_message: session.raw_message,
                });
              } else {
                Sessions.appendMsg("error", session.error);
              }
            }
          }
        }
        if (state.hasAfter) _showNewMessageBanner();
        else _hideNewMessageBanner();
        window.ChatNavigator?.syncMessages();
      }
      succeeded = true;
    } catch (error) {
      if (error.name !== "AbortError" && id === _activeId && state.controller === controller) {
        Sessions.appendMsg("info", escapeHtml(I18n.t("chat.history_load_failed")));
      }
      return false;
    } finally {
      if (state.controller === controller) {
        state.loading = false;
        state.replacing = false;
        if (!succeeded) state.hasAfter = wasHistorical;
      }
      // After loading finishes, re-evaluate the empty-state hint in case
      // the session is genuinely empty (no events + no existing DOM content).
      if (id === _activeId) {
        _updateEmptyHint();
        _refreshEditButtons(RenderTarget.outer());
      }
    }
    // A live message may have arrived after the server took its snapshot while
    // this detached window was loading. Reconcile before resuming live output.
    if (succeeded && !state.hasAfter && (state.liveRevision || 0) !== liveRevision && id === _activeId) {
      return _fetchHistory(id, null, false, { replace: true });
    }
    return succeeded;
  }

  // ── Private helpers ───────────────────────────────────────────────────

  // Return a human-readable relative label for a session with no name.
  // e.g. "Today 14:14" / "Yesterday" / "Mar 21"
  function _relativeTime(createdAt) {
    if (!createdAt) return I18n.t("sessions.untitled") || "Untitled";
    const d   = new Date(createdAt);
    const now = new Date();
    const pad = n => String(n).padStart(2, "0");
    const hhmm = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
    const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const dDay  = new Date(d.getFullYear(), d.getMonth(), d.getDate());
    const diffDays = Math.round((today - dDay) / 86400000);
    if (diffDays === 0) return `${I18n.t("sessions.today")} ${hhmm}`;
    if (diffDays === 1) return `${I18n.t("sessions.yesterday")} ${hhmm}`;
    return `${d.getMonth() + 1}/${d.getDate()} ${hhmm}`;
  }

  // Format a timestamp for display inside a message bubble.
  // Same-day: "HH:MM"; cross-day: localized date + "HH:MM".
  //
  // Accepts:
  //   - ISO string ("2026-04-30T21:45:00Z")
  //   - JS millisecond epoch (number ≥ 1e12)
  //   - Unix second epoch (number < 1e12) — what the Ruby backend emits via
  //     Time.now.to_f; we multiply by 1000 before handing to Date(), otherwise
  //     JS interprets 1.77e9 as ~1970-01-21 and we get bogus timestamps.
  function _msgDate(dateOrStr) {
    if (!dateOrStr) return null;
    let input = dateOrStr;
    if (typeof input === "number" && input < 1e12) input = input * 1000;
    const d = new Date(input);
    return isNaN(d) ? null : d;
  }

  function _formatMsgTime(dateOrStr) {
    const d = _msgDate(dateOrStr);
    if (!d) return "";
    const now = new Date();
    const pad = n => String(n).padStart(2, "0");
    const hhmm = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
    const sameYear = d.getFullYear() === now.getFullYear();
    const sameDay = sameYear &&
                    d.getMonth() === now.getMonth() &&
                    d.getDate()  === now.getDate();
    if (sameDay) return hhmm;
    const month = d.getMonth() + 1;
    const day = d.getDate();
    const date = sameYear
      ? I18n.t("time.monthDay", { month: month, day: day })
      : I18n.t("time.yearMonthDay", { year: d.getFullYear(), month: month, day: day });
    return `${date} ${hhmm}`;
  }

  // Append a .msg-time span to a message element. The normalized epoch is kept
  // on the span so a language switch can re-render the text in place.
  function _appendMsgTime(el, dateOrStr) {
    const d = _msgDate(dateOrStr);
    if (!d) return;
    const span = document.createElement("span");
    span.className   = "msg-time";
    span.textContent = _formatMsgTime(d);
    span.dataset.ts  = String(d.getTime());
    el.appendChild(span);
  }

  function _refreshMsgTimes() {
    document.querySelectorAll(".msg-time[data-ts]").forEach(span => {
      const ms = Number(span.dataset.ts);
      if (!Number.isNaN(ms)) span.textContent = _formatMsgTime(ms);
    });
  }

  // ── User message action bar (copy + edit) ───────────────────────────────

  const COPY_SVG = `<svg class="msg-user-copy-icon" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">` +
    `<rect width="14" height="14" x="8" y="8" rx="2" ry="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>` +
  `</svg>` +
  `<svg class="msg-user-copy-icon-check" viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">` +
    `<path d="M20 6 9 17l-5-5"/>` +
  `</svg>`;

  const EDIT_SVG = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">` +
    `<path d="M12 20h9"/><path d="M16.5 3.5a2.121 2.121 0 1 1 3 3L7 19l-4 1 1-4z"/>` +
  `</svg>`;

  const SPEAK_SVG =
    `<svg class="msg-speak-icon" viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">` +
      `<path d="M11 4.702a.705.705 0 0 0-1.203-.498L6.413 7.587A1.4 1.4 0 0 1 5.416 8H3a1 1 0 0 0-1 1v6a1 1 0 0 0 1 1h2.416a1.4 1.4 0 0 1 .997.413l3.383 3.384A.705.705 0 0 0 11 19.298z"/>` +
      `<path d="M16 9a5 5 0 0 1 0 6"/>` +
      `<path d="M19.364 18.364a9 9 0 0 0 0-12.728"/>` +
    `</svg>` +
    `<svg class="msg-speak-icon-stop" viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true">` +
      `<path fill-rule="evenodd" d="M12 2a10 10 0 1 0 0 20a10 10 0 0 0 0-20zM10 8.5h4a1.5 1.5 0 0 1 1.5 1.5v4a1.5 1.5 0 0 1-1.5 1.5h-4a1.5 1.5 0 0 1-1.5-1.5v-4A1.5 1.5 0 0 1 10 8.5z"/>` +
    `</svg>`;

  function _appendUserActionBar(el, wrap) {
    el.dataset.originalHtml = el.innerHTML;

    const bar = document.createElement("div");
    bar.className = "msg-user-actions";

    const copyBtn = document.createElement("button");
    copyBtn.type = "button";
    copyBtn.className = "msg-user-action-btn";
    copyBtn.setAttribute("aria-label", I18n.t("chat.copy"));
    copyBtn.title = I18n.t("chat.copy");
    copyBtn.innerHTML = COPY_SVG;
    copyBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const text = _extractUserBubbleText(el);
      _copyTextAndFlash(copyBtn, text);
    });

    const editBtn = document.createElement("button");
    editBtn.type = "button";
    editBtn.className = "msg-user-action-btn msg-edit-btn";
    editBtn.setAttribute("aria-label", I18n.t("chat.edit"));
    editBtn.title = I18n.t("chat.edit");
    editBtn.innerHTML = EDIT_SVG;
    editBtn.addEventListener("click", async (e) => {
      e.stopPropagation();
      if (_activeSessionIsRunning()) return;
      const ok = await Modal.confirmOnce(
        "clacky-edit-warn-dismissed",
        I18n.t("chat.edit.warn"),
        I18n.t("chat.edit.warnSkip")
      );
      if (!ok) return;
      _enterEditMode(el);
    });

    bar.appendChild(copyBtn);
    // Skip the edit affordance for messages already archived into a compressed
    // chunk — editing them would silently no-op on the backend.
    if (el.dataset.editable !== "false") bar.appendChild(editBtn);
    wrap.appendChild(bar);
    return bar;
  }

  function _activeSessionIsRunning() {
    return Sessions.find(Sessions.activeId)?.status === "running";
  }

  function _refreshEditButtons(container, status) {
    const running = (status || Sessions.find(Sessions.activeId)?.status) === "running" || Sessions.isHistoricalWindow();
    const btns = Array.from(container.querySelectorAll(".msg-edit-btn"));
    btns.forEach((btn, i) => {
      btn.style.display = !running && i === btns.length - 1 ? "" : "none";
    });

    if (running) {
      container.querySelectorAll(".msg-user.editing").forEach(el => _exitEditMode(el));
    }
  }

  function _extractUserBubbleText(el) {
    const clone = el.cloneNode(true);
    clone.querySelectorAll(".msg-user-actions, .msg-time").forEach(n => n.remove());
    return (clone.textContent || "").trim();
  }

  function _enterEditMode(el) {
    if (Sessions.isHistoricalWindow()) return;
    if (_activeSessionIsRunning() || el.classList.contains("editing")) return;
    el.classList.add("editing");

    const originalHtml = el.dataset.originalHtml || "";
    const originalText = (() => {
      const tmp = document.createElement("div");
      tmp.innerHTML = originalHtml;
      tmp.querySelectorAll(".msg-user-actions, .msg-time, .msg-pdf-badge, img").forEach(n => n.remove());
      return (tmp.textContent || "").trim();
    })();

    el.innerHTML = "";

    const wrap = document.createElement("div");
    wrap.className = "msg-user-edit-wrap";

    const textarea = document.createElement("textarea");
    textarea.className = "msg-user-edit-textarea";
    textarea.value = originalText;
    textarea.rows = 1;

    const actions = document.createElement("div");
    actions.className = "msg-user-edit-actions";

    const cancelBtn = document.createElement("button");
    cancelBtn.type = "button";
    cancelBtn.className = "msg-user-edit-cancel";
    cancelBtn.textContent = I18n.t("chat.cancel");
    cancelBtn.addEventListener("click", () => _exitEditMode(el));

    const sendBtn = document.createElement("button");
    sendBtn.type = "button";
    sendBtn.className = "msg-user-edit-send";
    sendBtn.textContent = I18n.t("chat.send");
    sendBtn.addEventListener("click", () => _submitEdit(el, textarea.value.trim()));

    const editIme = IME.track(textarea);
    textarea.addEventListener("keydown", (e) => {
      if (e.key === "Enter" && !e.shiftKey && !editIme.isComposing(e)) {
        e.preventDefault();
        _submitEdit(el, textarea.value.trim());
      }
      if (e.key === "Escape") _exitEditMode(el);
    });

    textarea.addEventListener("input", () => {
      textarea.style.height = "auto";
      textarea.style.height = textarea.scrollHeight + "px";
    });

    actions.appendChild(cancelBtn);
    actions.appendChild(sendBtn);
    wrap.appendChild(textarea);
    wrap.appendChild(actions);
    el.appendChild(wrap);

    requestAnimationFrame(() => {
      textarea.style.height = textarea.scrollHeight + "px";
      textarea.focus();
      textarea.setSelectionRange(textarea.value.length, textarea.value.length);
    });
  }

  function _exitEditMode(el) {
    el.classList.remove("editing");
    el.innerHTML = el.dataset.originalHtml || "";
  }

  function _submitEdit(el, newContent) {
    if (Sessions.isHistoricalWindow()) return;
    if (!newContent) return;
    if (!Sessions.activeId) return;
    if (_activeSessionIsRunning()) {
      _exitEditMode(el);
      return;
    }

    const createdAt = el.dataset.createdAt || null;

    // The backend drops this message and everything after it, then re-sends the
    // new content — mirror that with a fresh optimistic bubble, queued so the
    // echoed history_user_message stamps it instead of drawing a duplicate.
    let node = el.parentElement;
    while (node) {
      const next = node.nextSibling;
      node.remove();
      node = next;
    }
    Sessions.noteOptimisticUserBubble(
      Sessions.appendMsg("user", SkillAC.renderUserMessageHtml(newContent), { time: new Date() })
    );

    WS.send({ type: "edit_message", session_id: Sessions.activeId, content: newContent, created_at: createdAt });
  }

  // ── Assistant message action bar (time + copy) ──────────────────────────
  //
  // Mirrors the user bubble's hover bar: sits below the bubble, fades in on
  // hover, shows the date/time and a copy button. The raw markdown is read
  // from el.dataset.raw (set by the caller); clicks are handled via event
  // delegation (see _ensureCopyDelegation below).

  function _appendAssistantActionBar(host, createdAt) {
    const bar = document.createElement("div");
    bar.className = "msg-assistant-actions";

    const btn = document.createElement("button");
    btn.type      = "button";
    btn.className = "msg-copy-btn";
    btn.setAttribute("aria-label", I18n.t("chat.copy"));
    btn.title     = I18n.t("chat.copy");
    btn.innerHTML = COPY_SVG;
    bar.appendChild(btn);

    const bubble = host.classList.contains("msg-assistant-wrap")
      ? host.querySelector(".msg-assistant")
      : host;

    if (_canSpeak() && bubble && _speakableText(bubble)) {
      const speakBtn = document.createElement("button");
      speakBtn.type = "button";
      speakBtn.className = "msg-speak-btn";
      _setSpeakButtonLabel(speakBtn, "chat.speak");
      speakBtn.innerHTML = SPEAK_SVG;
      speakBtn.addEventListener("click", (e) => {
        e.stopPropagation();
        _toggleSpeak(speakBtn, bubble);
      });
      bar.appendChild(speakBtn);
    }

    if (createdAt) _appendMsgTime(bar, createdAt);
    host.appendChild(bar);
    _ensureCopyDelegation();
  }

  // ── Read aloud (Web Speech API) ─────────────────────────────────────────
  // Long utterances get cut off in some Chrome versions, so the text is split
  // into sentence-sized chunks and queued one at a time.

  let _speakState = null;

  function _canSpeak() {
    return typeof window !== "undefined" &&
      !!window.speechSynthesis &&
      typeof window.SpeechSynthesisUtterance === "function";
  }

  // Voices load asynchronously and the first getVoices() call may return an
  // empty list, so request them before the user clicks read aloud.
  if (_canSpeak() && window.speechSynthesis.getVoices) window.speechSynthesis.getVoices();

  // macOS lists novelty voices (Albert, Bad News, ...) ahead of the regular
  // en-US ones, and nothing in the API marks them, so prefer one by name.
  const PREFERRED_VOICES = { "en-us": "Samantha" };

  function _setSpeakButtonLabel(btn, key) {
    const label = I18n.t(key);
    btn.setAttribute("aria-label", label);
    btn.setAttribute("data-tooltip", label);
    btn.setAttribute("data-i18n-tooltip", key);
  }

  function _toggleSpeak(btn, bubble) {
    if (_speakState && _speakState.btn === btn) {
      _stopSpeaking();
      return;
    }
    if (_speakState) _stopSpeaking();

    const synth = window.speechSynthesis;
    const text = _speakableText(bubble);
    if (!text) return;

    const lang = /[\u3400-\u9fff]/.test(text) ? "zh-CN" : "en-US";
    const chunks = _splitForSpeech(text);
    const state = { btn: btn, chunks: chunks, index: 0, utterance: null };
    _speakState = state;

    btn.classList.add("is-speaking");
    _setSpeakButtonLabel(btn, "chat.stopSpeaking");

    const speakNext = () => {
      if (_speakState !== state) return;
      if (state.index >= state.chunks.length) {
        _finishSpeaking(state);
        return;
      }
      const u = new window.SpeechSynthesisUtterance(state.chunks[state.index++]);
      u.lang = lang;
      const voice = _pickVoice(synth, lang);
      if (voice) u.voice = voice;
      u.onend = speakNext;
      u.onerror = () => _finishSpeaking(state);
      state.utterance = u;
      synth.speak(u);
    };
    speakNext();
  }

  function _finishSpeaking(state) {
    if (_speakState !== state) return;
    _speakState = null;
    state.btn.classList.remove("is-speaking");
    _setSpeakButtonLabel(state.btn, "chat.speak");
  }

  function _stopSpeaking() {
    const state = _speakState;
    if (!state) return;
    _speakState = null;
    if (window.speechSynthesis && window.speechSynthesis.cancel) window.speechSynthesis.cancel();
    state.btn.classList.remove("is-speaking");
    _setSpeakButtonLabel(state.btn, "chat.speak");
  }

  function _pickVoice(synth, lang) {
    if (!synth.getVoices) return null;
    const voices = synth.getVoices() || [];
    const normalize = (code) => String(code || "").replace("_", "-").toLowerCase();
    const target = normalize(lang);
    const matches = voices.filter((v) => normalize(v.lang) === target);
    const preferred = PREFERRED_VOICES[target];
    const exact = matches.find((v) => preferred && String(v.name).startsWith(preferred)) || matches[0];
    if (exact) return exact;
    const prefix = target.slice(0, 2);
    return voices.find((v) => normalize(v.lang).startsWith(prefix)) || null;
  }

  function _splitForSpeech(text) {
    const sentences = text.match(/[^。！？!?\n]+?(?:[。！？!?]+|\.[ \t]+|\n+|$)/g) || [];
    const chunks = [];
    let buf = "";
    sentences.forEach((sentence) => {
      const t = sentence.replace(/\s+/g, " ").trim();
      if (!t) return;
      if (buf && buf.length + t.length + 1 > 220) {
        chunks.push(buf);
        buf = t;
      } else {
        buf = buf ? `${buf} ${t}` : t;
      }
    });
    if (buf) chunks.push(buf);
    return chunks;
  }

  // System feature: any assistant message containing GFM task-list items
  // (`- [ ] ...`) gets a "spawn" button on each UNCHECKED item, turning a
  // todo into its own session. The new session's first prompt is the item
  // text plus the full message for context.
  function _stripThink(text) {
    if (!text) return "";
    return text.replace(/<think>[\s\S]*?<\/think>/g, "").replace(/^\s+/, "");
  }

  function _enhanceTaskItems(el, rawText) {
    const seen = new Set();
    const context = _stripThink(rawText);
    el.querySelectorAll("li").forEach((li) => {
      const box = li.querySelector('input[type="checkbox"]');
      if (!box || box.checked) return;          // only unchecked todos
      if (seen.has(li)) return;
      seen.add(li);

      const text = li.textContent.trim();
      if (!text) return;

      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "msg-todo-spawn";
      btn.title = I18n.t("chat.todo.spawn");
      btn.textContent = I18n.t("chat.todo.spawn");
      btn.dataset.todoText = text;
      btn.dataset.todoContext = context;
      li.appendChild(btn);
    });
    _ensureTodoSpawnDelegation();
  }

  let _todoSpawnDelegationInstalled = false;
  function _ensureTodoSpawnDelegation() {
    if (_todoSpawnDelegationInstalled) return;
    const messages = RenderTarget.outer();
    if (!messages) return;
    _todoSpawnDelegationInstalled = true;
    messages.addEventListener("click", (e) => {
      const btn = e.target.closest(".msg-todo-spawn");
      if (!btn) return;
      e.preventDefault();
      e.stopPropagation();
      _spawnFromTodo(btn);
    });
  }

  async function _spawnFromTodo(btn) {
    if (btn.disabled) return;
    btn.disabled = true;
    const original = btn.textContent;
    btn.textContent = I18n.t("chat.todo.spawning");

    const todoText = btn.dataset.todoText || "";
    const context  = btn.dataset.todoContext || "";
    const prompt =
      `Task:\n${todoText}\n\n` +
      `--- Context (the message this task came from) ---\n${context}`;

    try {
      await Sessions.startWith(prompt, {
        name: todoText.slice(0, 60),
        display: `📋 ${todoText}`,
        source: "manual",
      });
    } catch (err) {
      btn.disabled = false;
      btn.textContent = original;
      alert(I18n.t("chat.todo.spawnFailed", { msg: err.message }));
    }
  }

  // Install the click-delegation listener on #messages exactly once.
  // Handles copy clicks for all current AND future assistant bubbles
  // AND code block copy buttons.
  let _copyDelegationInstalled = false;
  function _ensureCopyDelegation() {
    if (_copyDelegationInstalled) return;
    const messages = RenderTarget.outer();
    if (!messages) return;
    messages.addEventListener("click", (e) => {
      // ── Tool item: click header to expand/collapse args details ──
      const toolHeader = e.target.closest(".tool-item-header.tool-item-expandable");
      if (toolHeader) {
        e.preventDefault();
        e.stopPropagation();
        _toggleToolItemDetails(toolHeader.closest(".tool-item"));
        return;
      }
      // ── Search card: toggle between preview and full result list ──
      const moreBtn = e.target.closest(".search-card-more");
      if (moreBtn) {
        e.preventDefault();
        e.stopPropagation();
        const card = moreBtn.closest(".search-card");
        if (!card) return;
        const collapsed = card.classList.toggle("is-collapsed");
        moreBtn.textContent = collapsed
          ? I18n.t("chat.search.showAll", { count: moreBtn.dataset.total })
          : I18n.t("chat.search.showLess");
        return;
      }
      // ── Code block copy button ──
      const codeBtn = e.target.closest(".code-block-copy");
      if (codeBtn) {
        e.preventDefault();
        e.stopPropagation();
        const block = codeBtn.closest(".code-block");
        if (!block) return;
        const codeEl = block.querySelector("pre code");
        if (!codeEl) return;
        _copyTextAndFlash(codeBtn, codeEl.textContent || "");
        return;
      }
      // ── Message-level copy button ──
      const btn = e.target.closest(".msg-copy-btn");
      if (!btn) return;
      e.preventDefault();
      e.stopPropagation();
      const host = btn.closest(".msg-assistant-wrap, .msg-assistant");
      const bubble = host
        ? (host.classList.contains("msg-assistant-wrap") ? host.querySelector(".msg-assistant") : host)
        : null;
      if (!bubble) return;
      // Prefer the original raw markdown; fall back to rendered text.
      const raw = bubble.dataset.raw;
      const text = (raw && raw.length > 0) ? raw : _extractBubbleText(bubble);
      _copyTextAndFlash(btn, text);
    });
    _copyDelegationInstalled = true;
  }

  // Extract visible text from a rendered assistant bubble, excluding the
  // copy button itself, the (collapsed) .msg-time span, and any extra
  // selectors the caller wants left out.
  function _extractBubbleText(bubble, extraSelector) {
    const clone = bubble.cloneNode(true);
    let selector = ".msg-assistant-actions, .msg-copy-btn, .msg-speak-btn, .msg-time, .msg-todo-spawn";
    if (extraSelector) selector += `, ${extraSelector}`;
    clone.querySelectorAll(selector).forEach(n => n.remove());
    return (clone.textContent || "").trim();
  }

  // Text the read-aloud button speaks. Rendered text wins so images, video
  // and audio never contribute; thinking blocks are always skipped, even when
  // the user has expanded them. When the bubble has no rendered text
  // (media-only reply), fall back to the raw markdown with think blocks, image
  // syntax and media HTML tags stripped so filenames, URLs and markup are
  // never read aloud.
  function _speakableText(bubble) {
    const rendered = _extractBubbleText(bubble, ".thinking-block");
    if (rendered) return rendered;
    return _stripThink(bubble.dataset.raw || "")
      .replace(/!\[[^\]]*\]\((?:[^()]|\([^()]*\))*\)/g, " ")
      .replace(/<[^>]*>/g, " ")
      .trim();
  }

  // Copy text to clipboard with a legacy fallback, then flash the button
  // into its "copied" state for 1.5s.
  function _copyTextAndFlash(btn, text) {
    const flash = (ok) => {
      if (!ok) return;
      btn.classList.add("is-copied");
      const prevLabel = btn.getAttribute("aria-label");
      btn.setAttribute("aria-label", I18n.t("chat.copied"));
      btn.title = I18n.t("chat.copied");
      setTimeout(() => {
        btn.classList.remove("is-copied");
        btn.setAttribute("aria-label", prevLabel || I18n.t("chat.copy"));
        btn.title = I18n.t("chat.copy");
      }, 1500);
    };

    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(
        () => flash(true),
        () => _legacyCopy(text, flash)
      );
    } else {
      _legacyCopy(text, flash);
    }
  }

  // Fallback for browsers (or non-HTTPS contexts) without async clipboard API.
  function _legacyCopy(text, done) {
    try {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.setAttribute("readonly", "");
      ta.style.position = "absolute";
      ta.style.left = "-9999px";
      document.body.appendChild(ta);
      ta.select();
      const ok = document.execCommand("copy");
      document.body.removeChild(ta);
      done(ok);
    } catch (err) {
      console.warn("[copy] legacy copy failed:", err);
      done(false);
    }
  }

  // Build the unified load-more button.
  function _makeLoadMoreBtn(groupSource = null) {
    const btn = document.createElement("button");
    btn.className   = "btn-load-more-sessions";
    const loading   = groupSource ? _groups.get(groupSource).loadingMore : _loadingMore;
    btn.disabled    = loading;
    btn.textContent = loading ? I18n.t("sessions.loadingMore") : I18n.t("sessions.loadMore");
    btn.onclick = () => groupSource ? Sessions.loadMoreGroup(groupSource) : Sessions.loadMore();
    return btn;
  }

  function _makeSearchHeader(text) {
    const div = document.createElement("div");
    div.className = "session-search-group";
    div.textContent = text;
    return div;
  }

  // ── Sidebar list caching ──────────────────────────────────────────────
  // Everything a sidebar row renders from, so renderList() can tell a real
  // content change from a highlight-only one. The active id is deliberately
  // absent: switching sessions only moves the highlight, and rebuilding the
  // list for that is exactly the repaint we're avoiding (_syncActiveRow does it).
  let _listSignature = null;

  function _sessionRowSignature(s) {
    return [
      s.id,
      s.name,
      s.status,
      s.updated_at || s.created_at,
      s.total_tasks || 0,
      s.pinned ? 1 : 0,
      s.project_id || "",
      s.agent_profile || "",
      s.source || "",
      s._matchVia || "",
      s.search_snippet || "",
      _recentlyDone.has(s.id) ? 1 : 0,
    ].join("\u0001");
  }

  // Dot of a folded-group entry: the most urgent status among the rows it
  // folds. Computed once per render so the entry and the list signature share
  // one source — a dot missing from the signature survives the short-circuit
  // and leaves a finished background session looking live.
  //
  // `_extraSessions` must be scanned too: a session created by the backend
  // (e.g. a scheduler run) only reaches the client as a session_update, which
  // patch() stores there — it would otherwise never light the dot.
  function _groupDotStatuses(mainRows) {
    const dots = new Map(GROUP_SOURCES.map(source => [source, null]));
    [mainRows, _extraSessions].forEach(rows => rows.forEach(s => {
      if (!s || s.project_id || !dots.has(s.source)) return;
      const current = dots.get(s.source);
      if (s.status === "running") dots.set(s.source, "running");
      else if (s.status === "awaiting_feedback" && current !== "running") dots.set(s.source, "awaiting_feedback");
      else if (current === null && _recentlyDone.has(s.id)) dots.set(s.source, "done");
    }));
    return dots;
  }

  function _listSignatureFor(visible, groupDots) {
    const groups = GROUP_SOURCES.map(source => {
      const g = _groups.get(source);
      return [source, g.count, g.latestUpdatedAt || "", g.hasMore ? 1 : 0, groupDots.get(source) || ""].join("\u0002");
    }).join("\u0003");
    return [
      I18n.lang(),
      _groupView || "",
      _hasMore ? 1 : 0,
      groups,
      visible.map(_sessionRowSignature).join("\u0004"),
    ].join("\u0005");
  }

  function _syncActiveRow(list) {
    if (!list) return;
    list.querySelectorAll(".session-item[data-session-id]").forEach(el => {
      el.classList.toggle("active", el.dataset.sessionId === _activeId);
    });
  }

  function _revealActiveRow(list) {
    if (!list) return;
    const activeEl = list.querySelector(".session-item.active");
    const sidebarList = document.getElementById("sidebar-list");
    if (!activeEl || !sidebarList) return;
    // Only scroll when the active row is not already fully visible.
    // The "Sessions" divider is position:sticky at the top of
    // #sidebar-list, so the usable viewport starts *below* it — treat
    // that as the top edge, otherwise a row tucked under the header
    // reads as "visible" and never gets revealed.
    const header = sidebarList.querySelector(".sidebar-divider");
    const headerH = (header && header.offsetParent) ? header.offsetHeight : 0;
    const listRect = sidebarList.getBoundingClientRect();
    const rowRect = activeEl.getBoundingClientRect();
    const topEdge = listRect.top + headerH;
    if (rowRect.top < topEdge) {
      sidebarList.scrollTop += rowRect.top - topEdge;
    } else if (rowRect.bottom > listRect.bottom) {
      sidebarList.scrollTop += rowRect.bottom - listRect.bottom;
    }
  }

  // ── Private render helper ─────────────────────────────────────────────
  // Escape regex metacharacters so a user query can be safely substituted
  // into a RegExp constructor (used to build a case-insensitive highlighter).
  function _escapeRegex(s) {
    return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  }

  // Wrap occurrences of `query` inside `text` with <mark>. Both inputs are
  // first HTML-escaped so the resulting fragment is safe to inject.
  function _highlightSnippet(text, query) {
    const safe = escapeHtml(text || "");
    const q = (query || "").trim();
    if (!q) return safe;
    const re = new RegExp(_escapeRegex(escapeHtml(q)), "gi");
    return safe.replace(re, (m) => `<mark>${m}</mark>`);
  }

  // Re-center a snippet around its first match so the keyword is always
  // visible in a single-line ellipsis layout. Backend already gives us a
  // ±N byte window, but for ASCII-heavy lines that's still wider than the
  // sidebar can render on one line. We trim the head when the match sits
  // too far to the right, keeping ~`headRoom` chars before it and snapping
  // forward to a word boundary so the head never starts mid-token.
  function _centerSnippet(text, query, headRoom = 28) {
    const t = (text || "").trim();
    const q = (query || "").trim();
    if (!q) return t;
    const idx = t.toLowerCase().indexOf(q.toLowerCase());
    if (idx <= headRoom) return t;
    let from = idx - headRoom;
    const space = t.indexOf(" ", from);
    if (space !== -1 && space - from <= 12) from = space + 1;
    return "…" + t.slice(from).replace(/^…\s*/, "");
  }

  // Snippets are raw grep hits from session JSON / chunk markdown, so drop
  // JSON escapes plus the markdown syntax that reads as noise in a one-line
  // teaser (**bold**, `code`, [label](url), list markers, stray ellipses).
  function _cleanSnippet(text) {
    return (text || "")
      .replace(/```[\s\S]*?```/g, " ")
      .replace(/\\[nrt]/g, " ")
      .replace(/\\(["\\/])/g, "$1")
      .replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1")
      .replace(/(^|\s)[-*+>]\s+/g, "$1")
      .replace(/(^|\s)#{1,6}\s+/g, "$1")
      .replace(/\*\*([^*]+)\*\*/g, "$1")
      .replace(/__([^_]+)__/g, "$1")
      .replace(/~~([^~]+)~~/g, "$1")
      // Orphan markers left behind when the grep window cuts a pair in half.
      .replace(/(?<![\w*])\*{2,}(?![\w*])/g, "")
      .replace(/`/g, "")
      .replace(/<\/?[a-zA-Z][^>]{0,40}>/g, " ")
      // Multi-byte chars that grep cut in half surface as consecutive "?".
      .replace(/\?{2,}/g, "…")
      // JSON key/value remnants when the hit lands inside a serialized field.
      .replace(/^…?\s*"?[^"]{0,24}"\s*:\s*/, "…")
      .replace(/…\s*["'，,、。；;：:\s]+/g, "…")
      .replace(/([\u4e00-\u9fff）)】」])\?+(?=…|\.\.\.)/g, "$1…")
      .replace(/^[":;,\s]+|[";,\s]+$/g, "")
      .replace(/(?:…|\.{3,})+/g, "…")
      .replace(/([，。；：、！？）】」])\s+/g, "$1")
      .replace(/\s+/g, " ")
      .trim();
  }

  // Reveal a single-line overflowing label on hover. Callers provide their
  // own viewport/content selectors and CSS properties so the measurement and
  // motion behaviour stays consistent across compact UI surfaces.
  function _setupHorizontalTextOverflow(item, {
    viewportSelector,
    contentSelector,
    activeClass,
    distanceProperty,
    durationProperty,
    fadeClass = null,
    fadeDelay = 300,
    revealPadding = 16,
    measureDelay = 170,
  }) {
    const viewport = item.querySelector(viewportSelector);
    const content = viewport?.querySelector(contentSelector);
    if (!viewport || !content) return;

    let measureTimer = null;
    let fadeTimer = null;
    item.addEventListener("pointerenter", () => {
      clearTimeout(measureTimer);
      clearTimeout(fadeTimer);
      measureTimer = setTimeout(() => {
        const overflow = content.scrollWidth - viewport.clientWidth;
        if (overflow <= 1) return;

        // Move the final characters just inside the fade instead of leaving
        // them permanently translucent at the viewport edge.
        const distance = overflow + revealPadding;
        const duration = Math.min(8, Math.max(1.4, distance / 45));
        item.style.setProperty(distanceProperty, `${distance}px`);
        item.style.setProperty(durationProperty, `${duration}s`);
        item.classList.add(activeClass);
        // Mirrors the CSS transition delay: a leading fade that shows up first
        // would dim the opening glyphs before they start moving.
        if (fadeClass) fadeTimer = setTimeout(() => item.classList.add(fadeClass), fadeDelay);
      }, measureDelay);
    });
    item.addEventListener("pointerleave", () => {
      clearTimeout(measureTimer);
      clearTimeout(fadeTimer);
      measureTimer = null;
      item.classList.remove(activeClass);
      if (fadeClass) item.classList.remove(fadeClass);
      item.style.removeProperty(distanceProperty);
      item.style.removeProperty(durationProperty);
    });
  }

  // Reveal an overflowing session title without moving its badges or action
  // button. The delay lets the hover action-button transition settle before
  // the available title width is measured.
  function _setupSessionNameOverflow(item) {
    _setupHorizontalTextOverflow(item, {
      viewportSelector: ".session-name__text",
      contentSelector: ".session-name__content",
      activeClass: "session-name-scrolling",
      fadeClass: "session-name-leading-fade",
      distanceProperty: "--session-name-scroll-distance",
      durationProperty: "--session-name-scroll-duration",
    });
  }

  //
  // Build and append a single session-item <div> into `container`.
  // Used by both the general list and the coding section.
  // Session display title, shared by the sidebar rows and the header title:
  // cron sessions embed a glyph prefix, and built-in setup sessions ship fixed
  // English names that must follow the UI language.
  const CRON_NAME_PREFIXES = ["\u23F0 ", "\u25B6 "];
  const BUILTIN_SETUP_NAMES = {
    "Onboard":           "sessions.setup.name",
    "🌐 Browser Setup":   "sessions.setup.browser.name",
  };

  function _sessionDisplayName(s) {
    const cronPrefix = CRON_NAME_PREFIXES.find(p => s.name && s.name.startsWith(p)) || "";
    const storedName = (cronPrefix ? s.name.slice(cronPrefix.length) : s.name)
      || _relativeTime(s.created_at);
    const nameKey = s.source === "setup" ? BUILTIN_SETUP_NAMES[storedName] : null;
    return { cronPrefix, nameKey, text: nameKey ? I18n.t(nameKey) : storedName };
  }

  function _renderSessionItem(container, s) {
    const el = document.createElement("div");
    el.className = "session-item" + (s.id === _activeId ? " active" : "");
    el.dataset.sessionId = s.id; // Add data attribute for easier lookup
    if (s.project_id) el.dataset.projectId = s.project_id;
    if (s.pinned) el.classList.add("pinned");
    
    // Cron sessions embed a "⏰ " (scheduled) or "▶ " (manually run) prefix in
    // their name — render either as the lucide alarm-clock-check icon instead
    // of the raw glyph.
    const { cronPrefix, nameKey, text: displayName } = _sessionDisplayName(s);
    const cronIcon = cronPrefix
      ? `<svg class="session-cron-icon" xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="13" r="8"/><path d="M5 3 2 6"/><path d="m22 6-3-3"/><path d="M6.38 18.7 4 21"/><path d="M17.64 18.67 20 21"/><path d="m9 13 2 2 4-4"/></svg>`
      : (nameKey === "sessions.setup.browser.name"
        ? `<svg class="session-cron-icon" xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/><path d="M2 12h20"/></svg>`
        : "");
    const q = (_filter.q || "").trim();
    const nameHtml = (q && s._matchVia === "name" && s.name)
      ? _highlightSnippet(displayName, q)
      : escapeHtml(displayName);

    // Meta line — prefer relative time of last activity. Tasks count is
    // only shown when > 0 to avoid visual noise on fresh sessions.
    // Cost is intentionally dropped from the list (move to hover/details).
    const metaParts = [];
    if (s.total_tasks && s.total_tasks > 0) {
      metaParts.push(I18n.t("sessions.metaTasks", { n: s.total_tasks }));
    }
    metaParts.push(_relativeTime(s.updated_at || s.created_at));
    const metaText = metaParts.join('<span class="session-meta-sep"></span>');

    // Source badge — primary identity (cron/channel/setup).
    // Coding is the agent_profile (what kind of assistant is inside); we
    // show it as a subdued neutral badge alongside — they don't conflict
    // because source is "how the session was created" and coding is "what
    // agent runs inside". Using a muted badge for coding avoids drawing
    // attention away from the running-state dot, which is more important.
    const badgeKey = SOURCE_BADGE_KEYS[s.source] || null;
    const badgeHtml = badgeKey
      ? `<span class="session-badge session-badge--${s.source}">${I18n.t(badgeKey)}</span>`
      : "";

    // Agent profile badge: any non-general profile gets a badge. Coding
    // (built-in) keeps its i18n label + hollow neutral style; extension /
    // custom agents fall back to their configured title (or profile id).
    let agentBadgeHtml = "";
    const profile = s.agent_profile;
    if (profile && profile !== "general") {
      if (profile === "coding") {
        agentBadgeHtml = `<span class="session-badge session-badge--coding">${I18n.t("sessions.badge.coding")}</span>`;
      } else {
        const meta = _agentsById && _agentsById[profile];
        const isZh = I18n.lang && I18n.lang().startsWith("zh");
        const label = (meta && ((isZh && meta.title_zh) || meta.title)) || profile;
        const safeLabel = escapeHtml(label);
        agentBadgeHtml = `<span class="session-badge session-badge--agent" title="${safeLabel}">${safeLabel}</span>`;
      }
    }

    // Pin icon (always visible for pinned sessions)
    const pinIcon = s.pinned ? `<span class="session-pin-icon"><svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" xmlns="http://www.w3.org/2000/svg" style="transform:rotate(45deg);display:block"><line x1="12" y1="17" x2="12" y2="22"/><path d="M5 17h14v-1.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V6h1a2 2 0 0 0 0-4H8a2 2 0 0 0 0 4h1v4.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24Z"/></svg></span>` : "";

    // Status dot. Idle is the resting state for most sessions and gets no
    // permanent marker — but a session that just finished keeps a transient
    // dot so background completions don't go unnoticed.
    const dotStatus = (s.status && s.status !== "idle")
      ? s.status
      : (_recentlyDone.has(s.id) ? "done" : null);
    const dotHtml = dotStatus
      ? `<span class="session-dot dot-${dotStatus}" title="${escapeHtml(I18n.t(`sessions.dot.${dotStatus}`))}"></span>`
      : "";

    const snippetHtml = (s._matchVia === "content" && s.search_snippet)
      ? `<div class="session-snippet">${_highlightSnippet(_centerSnippet(_cleanSnippet(s.search_snippet), _filter.q), _filter.q)}</div>`
      : "";

    el.innerHTML = `
      <div class="session-body">
        <div class="session-name">${dotHtml}${cronIcon}<span class="session-name__text"><span class="session-name__content">${nameHtml}</span></span>${badgeHtml}${agentBadgeHtml}${pinIcon}</div>
        <div class="session-meta">${metaText}</div>
        ${snippetHtml}
      </div>
      <button class="session-actions-btn" title="Actions"><svg width="14" height="14" viewBox="0 0 14 14" fill="none" xmlns="http://www.w3.org/2000/svg"><circle cx="2.5" cy="7" r="1.2" fill="currentColor"/><circle cx="7" cy="7" r="1.2" fill="currentColor"/><circle cx="11.5" cy="7" r="1.2" fill="currentColor"/></svg></button>`;

    // WebKit never dispatches click on a draggable element: pressing one starts
    // a native drag session instead, so a row that is draggable clicks "dead"
    // in Safari and users had to press twice. Select on pointerup instead —
    // WebKit still delivers that — and keep the click handler as the fallback
    // for engines that do fire it. Both drag-to-composer and single-click
    // selection then work.
    const SELECT_SLOP = 6; // px the pointer may wobble and still count as a click
    let downPoint = null;
    let dragStarted = false;
    let selectHandled = false;
    let suppressSelectUntil = 0;

    el.draggable = true;

    el.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 || e.target.closest(".session-actions-btn")) {
        downPoint = null;
        return;
      }
      downPoint = { x: e.clientX, y: e.clientY };
      dragStarted = false;
      selectHandled = false;
    });

    el.addEventListener("pointerup", (e) => {
      const start = downPoint;
      downPoint = null;
      if (e.button !== 0 || !start || dragStarted || selectHandled) return;
      if (performance.now() < suppressSelectUntil) return;
      if (Math.max(Math.abs(e.clientX - start.x), Math.abs(e.clientY - start.y)) > SELECT_SLOP) return;
      selectHandled = true;
      Sessions.select(s.id);
    });

    el.addEventListener("pointercancel", () => { downPoint = null; });

    el.addEventListener("dragstart", (e) => {
      if (e.target.closest(".session-actions-btn")) {
        e.preventDefault();
        return;
      }
      dragStarted = true;
      el.classList.add("is-dragging");
      const started = Composer.beginReferenceDrag(e.dataTransfer, {
        type: "session",
        name: displayName,
        sessionId: s.id,
      });
      if (!started) {
        el.classList.remove("is-dragging");
        e.preventDefault();
      }
    });
    el.addEventListener("dragend", () => {
      el.classList.remove("is-dragging");
      dragStarted = false;
      // The release that ends a drag can still deliver a pointerup/mouseup;
      // don't let it read as a selection.
      suppressSelectUntil = performance.now() + 400;
    });

    el.onclick = (e) => {
      // Ignore clicks on the actions button
      if (e.target.closest(".session-actions-btn")) return;
      if (selectHandled) {
        selectHandled = false; // pointerup already selected
        return;
      }
      if (performance.now() < suppressSelectUntil) {
        e.preventDefault();
        return;
      }
      Sessions.select(s.id);
    };

    // Right-click context menu
    el.oncontextmenu = (e) => {
      e.preventDefault();
      Sessions._closeActionsMenu();
      _showContextMenu(e, s);
    };

    // Actions button - show menu
    const actionsBtn = el.querySelector(".session-actions-btn");
    actionsBtn.onclick = (e) => {
      e.stopPropagation();
      if (document.querySelector(".session-actions-menu")?.dataset.sessionId === s.id) {
        Sessions._closeActionsMenu();
        return;
      }
      Sessions._showActionsMenu(e.target, s);
    };

    container.appendChild(el);
    _setupSessionNameOverflow(el);
  }

  // ── Folded group entry (e.g. "Scheduled Tasks" / "Extensions") ────────
  // `dotStatus` mirrors a normal session's status dot, using the most urgent
  // state among the folded sessions; null renders no dot at all.
  function _renderGroupItem(container, source, count, dotStatus = null) {
    const el = document.createElement("div");
    el.className = `session-item group-item group-item--${source}`;
    const dotHtml = dotStatus ? `<span class="session-dot dot-${dotStatus}"></span>` : "";
    el.innerHTML = `
      <div class="session-body">
        <div class="session-name">
          ${dotHtml}
          ${GROUP_ICONS[source]}
          <span class="session-name__text">${I18n.t(`sessions.group.${source}`)} (${count})</span>
        </div>
        <div class="session-meta">${I18n.t("sessions.groupMeta", { n: count })}</div>
      </div>
    `;
    el.onclick = () => {
      _groupView = source;
      Sessions.renderList();
      // Entering a sub-view starts at the top of the list, not wherever the
      // outer list happened to be scrolled.
      const sidebarList = document.getElementById("sidebar-list");
      if (sidebarList) sidebarList.scrollTop = 0;
      // Always (re-)load the freshest first page on entering the sub-view.
      // Independent cursor — never touches the outer list's pagination.
      Sessions.loadMoreGroup(source, { reset: true });
    };
    container.appendChild(el);
  }

  // ── Chat-section header visibility ────────────────────────────────────
  function _updateChatHeader(groupSource) {
    const chatSection   = document.getElementById("chat-section");
    if (!chatSection) return;

    const normalHeader  = chatSection.querySelector(":scope > .sidebar-divider:first-of-type");
    const groupHeader   = document.getElementById("group-view-header");

    if (groupSource) {
      if (normalHeader) normalHeader.style.display = "none";
      if (groupHeader) {
        groupHeader.style.display = "";
        const title = groupHeader.querySelector("[data-group-title]");
        if (title) title.innerHTML = `${GROUP_ICONS[groupSource]}${I18n.t(`sessions.group.${groupSource}`)}`;
      }
    } else {
      if (normalHeader) normalHeader.style.display = "";
      if (groupHeader)  groupHeader.style.display  = "none";
    }
  }



  // Compact a working directory for the status bar: keep a short leading
  // anchor (up to two segments, e.g. "/Users/leo") plus as many trailing
  // segments as fit, ellipsising the middle so the current directory name
  // stays visible. The full path lives in title/dataset, not here.
  function _compactWorkingDir(p, maxLen = 40) {
    if (!p) return p;
    if (p.length <= maxLen) return p;

    const abs = /^[\\/]/.test(p);
    const segs = p.split(/[\\/]+/).filter((s) => s !== "");
    if (!segs.length) return p;

    // The final segment (current directory name) must always stay intact;
    // shrink the leading anchor first when a longer tail won't fit.
    for (let headCount = Math.min(2, segs.length - 1); headCount >= 0; headCount--) {
      const headStr = headCount > 0
        ? (abs ? "/" : "") + segs.slice(0, headCount).join("/")
        : "";
      let budget = maxLen - headStr.length - 3; // reserve "/…/"
      const tail = [];
      for (let i = segs.length - 1; i >= headCount; i--) {
        const need = segs[i].length + (tail.length ? 1 : 0);
        if (need > budget) break;
        tail.unshift(segs[i]);
        budget -= need;
      }
      if (tail.length) {
        return (headStr ? headStr + "/…/" : "…/") + tail.join("/");
      }
    }
    // Final segment alone exceeds maxLen — cut it (practically never).
    return "…/" + segs[segs.length - 1].slice(-Math.max(1, maxLen - 2));
  }

  // ── Public API ─────────────────────────────────────────────────────────
  return {
    get all()        { return _sessions; },
    get activeId()   { return _activeId; },
    get searchOpen() { return _searchOpen; },
    find: id => _sessions.find(s => s.id === id)
              || _extraSessions.find(s => s.id === id),

    /** Return the next available "Session N" name based on loaded sessions. */
    nextDefaultName() {
      const maxN = _sessions.reduce((max, s) => {
        const m = s.name && s.name.match(/^Session (\d+)$/);
        return m ? Math.max(max, parseInt(m[1], 10)) : max;
      }, 0);
      return "Session " + (maxN + 1);
    },

    // Async variant of `find`: when not found in memory, falls back to
    // GET /api/sessions/:id which returns the on-disk session merged with
    // any live in-memory state (see SessionRegistry#snapshot in
    // session_registry.rb). Resolved rows are cached in `_extraSessions`
    // so subsequent synchronous `find` calls hit too. Returns null on
    // 404 / network error.
    //
    // Use this in code paths where missing-id should NOT silently fail
    // (Router navigation: search clicks, URL deep links, share links,
    // browser back/forward, notification jumps). For tight synchronous
    // paths (WS dispatch, status updates) keep using `find`.
    async findOrFetch(id) {
      if (!id) return null;
      const local = _sessions.find(s => s.id === id)
                 || _extraSessions.find(s => s.id === id);
      if (local) return local;
      try {
        const resp = await fetch(`/api/sessions/${encodeURIComponent(id)}`);
        if (!resp.ok) return null;
        const data = await resp.json();
        if (!data || !data.session) return null;
        // Race guard: another caller may have hydrated meanwhile.
        if (!_sessions.find(s => s.id === id)
            && !_extraSessions.find(s => s.id === id)) {
          _extraSessions.push(data.session);
        }
        return data.session;
      } catch (e) {
        console.error("Sessions.findOrFetch failed:", e);
        return null;
      }
    },

    // Composer entry point — called by Skill autocomplete keydown handler
    // (in app.js) when the user presses Enter without an active completion.
    // Will be internalised once the Skill autocomplete moves into skills.js.
    sendMessage: _sendMessage,
    // Markdown pipeline shared with panels that render agent text outside the
    // main conversation (the side chat). Same <think> extraction, same marked
    // config, so a message reads identically in both places.
    renderMarkdown: _renderMarkdown,
    // Reference badges (quote / mention chips) drawn on user bubbles, shared
    // with the side chat so a forwarded message keeps its provenance.
    renderReferenceBadge: _renderMentionBadge,
    // Tool rows: the exact elements the main conversation builds for a tool
    // run, exposed so a panel shows the same grouping, collapse, args pane,
    // diffs and stdout instead of growing a look-alike that drifts.
    toolView: {
      makeGroup: _makeToolGroup,
      addCall: _addToolCallToGroup,
      complete: _completeToolItem,
      collapse: _collapseToolGroup,
      toggleDetails: _toggleToolItemDetails,
      // Search hits and markdown documents leave the row and become their own
      // card below the group; a panel needs the same rule, not a copy of it.
      isPromoted: _isPromotedToolResult,
      promoteResult: _promoteToolResult,
    },
    // Composer entry point for "add to chat" on a file in the Files tab: the
    // caller passes an entry ({ name, path, size }) and gets it staged in the
    // attachment strip. Returns false when nothing was staged.
    attachWorkspaceFile: attachWorkspaceFile,
    // ── Init ──────────────────────────────────────────────────────────────
    init() {
      _initNewMessageBanner();
      _initEmptyHint();

      _initSectionCollapse();

      _initNewSessionControls();
      _initComposer();
      if (!window.CLACKY_CHAT_ONLY) _initSearch();
      _initMessageHistory();
      Sessions._initTodoPanel();
      // Quote-on-selection: floating quote button over message selections.
      // quote-select.js is loaded after sessions.js; it's available at init
      // time because app.js (which calls Sessions.init()) loads last.
      if (typeof QuoteSelect !== "undefined") QuoteSelect.init();
      _ensureAgentsLoaded().then(() => Sessions.renderList());
      // Re-render session list (badges/labels) and message timestamps when the
      // user switches language
      document.addEventListener("langchange", () => {
        Sessions.renderList();
        _refreshMsgTimes();
      });

      // Group sub-view back button
      document.getElementById("group-view-header")
        .addEventListener("click", () => {
          _groupView = null;
          Sessions.renderList();
        });

      // Browsers block file:// navigation from http:// pages. Intercept clicks on
      // file:// links and delegate to the backend API.
      // Local deployments (localhost / 127.0.0.1 / ::1): open the file with the
      // OS default handler.  Remote deployments: download the file.
      document.addEventListener("click", async (e) => {
        const attachment = e.target.closest?.(".msg-file-open[data-file-path]");
        if (attachment) {
          e.preventDefault();
          let filePath = attachment.dataset.filePath || "";
          try { filePath = decodeURIComponent(filePath); } catch (_) { /* use raw path */ }
          _openAttachment(filePath);
          return;
        }

        // Localhost dev-server URLs open in the preview panel instead of a new
        // tab (local deployments only — the proxy can't reach a remote user's
        // localhost). Links that belong to the platform (not a dev server) opt
        // out with data-open-external, so they still get a real browser tab.
        const localLink = e.target.closest("a[href]");
        if (localLink && !localLink.hasAttribute("data-open-external")) {
          const href = localLink.getAttribute("href") || "";
          if (/^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?([/?#]|$)/i.test(href) &&
              ["localhost", "127.0.0.1", "::1"].includes(window.location.hostname) &&
              window.Clacky && Clacky.Preview) {
            e.preventDefault();
            Clacky.Preview.open(href);
            return;
          }
        }

        const link = e.target.closest("a[href^='file://']");
        if (!link) return;
        e.preventDefault();
        const filePath = _filePathFromHref(link.getAttribute("href"));
        if (!filePath) return;

        const hostname = window.location.hostname;
        const isLocal = ["localhost", "127.0.0.1", "::1"].includes(hostname);

        // Local deployments: open the file in the Files tab of the aside
        // panel (inline preview; binary formats show an "open with app"
        // fallback page). Fall back to the OS default handler when the
        // viewer is unavailable.  Remote deployments: download the file.
        if (isLocal && window.Clacky && Clacky.WorkspaceView && Clacky.WorkspaceView.openFile(filePath)) return;
        const action = isLocal ? "open" : "download";

        try {
          const resp = await fetch("/api/file-action", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ path: filePath, action })
          });

          if (action === "download" && resp.ok) {
            const blob = await resp.blob();
            const url = URL.createObjectURL(blob);
            const a = document.createElement("a");
            a.href = url;
            a.download = filePath.split("/").pop() || "download";
            document.body.appendChild(a);
            a.click();
            a.remove();
            URL.revokeObjectURL(url);
          }
        } catch (err) {
          console.error("file-action failed:", err);
        }
      });
    },

    // ── List management ───────────────────────────────────────────────────

    /** Populate list from initial session_list WS event (connect only). */
    setAll(list, hasMore = false, groups = {}, nextCursor = null) {
      _sessions.length = 0;
      _sessions.push(...list);
      _hasMore = !!hasMore;
      _cursor  = nextCursor;
      _groups.forEach(g => { g.count = 0; g.latestUpdatedAt = null; });
      _applyGroupStats(groups);
    },

    /** Whether a full snapshot sorts inside the loaded pages of the main
     *  list. Grouped sessions render behind their group entry instead. */
    belongsToLoadedPage(session) {
      if (_groupOf(session) || session.archived_at) return false;
      if (session.pinned || !_hasMore || !_cursor) return true;
      const t = session.updated_at || session.created_at;
      if (!t) return false;
      // Same-second ties fall back to the server's id order, like the cursor itself.
      const diff = new Date(t) - new Date(_cursor.before);
      return diff > 0 || (diff === 0 && session.id >= _cursor.before_id);
    },

    /** Insert or refresh a newly created session in the local list. */
    add(session) {
      if (!session || !session.id) return;

      const existing  = _sessions.find(s => s.id === session.id);
      const extraIdx  = _extraSessions.findIndex(s => s.id === session.id);
      const extra     = extraIdx === -1 ? null : _extraSessions[extraIdx];
      const extraWasCounted = _countedExtraIds.delete(session.id);

      if (existing) {
        const previousGroup = _groupOf(existing);
        if (extra) {
          if (extraWasCounted) {
            const extraGroup = _groupOf(extra);
            if (extraGroup) extraGroup.count = Math.max(0, extraGroup.count - 1);
          }
          Object.assign(existing, extra);
          _extraSessions.splice(extraIdx, 1);
        }
        Object.assign(existing, session);

        const nextGroup = _groupOf(existing);
        if (previousGroup !== nextGroup) {
          if (previousGroup) previousGroup.count = Math.max(0, previousGroup.count - 1);
          if (nextGroup) nextGroup.count++;
        }
        return;
      }

      const inserted = extra ? { ...extra, ...session } : session;
      const previousGroup = extra && extraWasCounted ? _groupOf(extra) : null;
      if (extra) _extraSessions.splice(extraIdx, 1);
      _sessions.push(inserted);

      const nextGroup = _groupOf(inserted);
      if (previousGroup !== nextGroup) {
        if (previousGroup) previousGroup.count = Math.max(0, previousGroup.count - 1);
        if (nextGroup) nextGroup.count++;
      }
    },

    // Create a session, queue a command to run once subscribed, and navigate to
    // it. The user bubble is rendered locally on the "subscribed" event (see
    // ws-dispatcher), so callers never touch history or WS timing.
    // Returns the created session.
    async startWith(command, { name, source = "setup", display = null, agentProfile = null, agentProfiles = null } = {}) {
      if (!name) {
        name = Sessions.nextDefaultName();
      }

      const payload = { name, source, agent_profile: agentProfile || undefined };
      if (Array.isArray(agentProfiles) && agentProfiles.length) payload.agent_profiles = agentProfiles;
      const res  = await fetch("/api/sessions", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify(payload),
      });
      const data = await res.json();
      if (!res.ok) {
        const err = new Error(data.error || "failed to create session");
        err.code = data.code;
        err.params = data.params;
        throw err;
      }
      const session = data.session;
      if (!session) throw new Error("no session returned");

      Sessions.add(session);
      Sessions.renderList();
      Sessions.setPendingMessage(session.id, command, display);
      Sessions.select(session.id);
      return session;
    },

    /** Patch a single session's fields (from session_update event).
     *  Unknown sessions stay in the extra cache until an explicit creation
     *  update promotes them, preserving the paged sidebar boundary. */
    patch(id, fields) {
      if (id === _activeId && fields.status && fields.status !== "error") Sessions.archiveErrors();
      const s = _sessions.find(s => s.id === id);
      const extra = _extraSessions.find(e => e.id === id);
      const before = s || extra;
      const wasGroup = _groupOf(before);

      if (s) {
        Object.assign(s, fields);
      } else {
        // _extraSessions keeps the session findable without inserting it into
        // _sessions, which would pollute the loadMore cursor (sessions outside
        // the current page must not affect the pagination boundary).
        if (extra) {
          Object.assign(extra, fields);
        } else {
          _extraSessions.push({ id, ...fields });
        }
      }

      const updated = s || _extraSessions.find(e => e.id === id);
      if (id === _activeId && "name" in fields) Sessions.updateChatHeader(updated);
      const isGroup = _groupOf(updated);
      if (wasGroup !== isGroup) {
        if (wasGroup) wasGroup.count = Math.max(0, wasGroup.count - 1);
        if (isGroup)  isGroup.count++;
      }

      if (isGroup) {
        const t = updated.updated_at || updated.created_at;
        if (t && (!isGroup.latestUpdatedAt || t > isGroup.latestUpdatedAt)) {
          isGroup.latestUpdatedAt = t;
        }
      }

      if (!s) {
        if (wasGroup !== isGroup) {
          if (isGroup) _countedExtraIds.add(id);
          else _countedExtraIds.delete(id);
        }
      }
    },

    /** Flag a session as just-finished so the sidebar shows a transient dot.
     *  No-op for the session the user is already looking at. */
    markDone(id) {
      if (!id || id === _activeId) return;
      clearTimeout(_recentlyDone.get(id)?.timer);
      _recentlyDone.set(id, { summary: null, timer: setTimeout(() => {
        _recentlyDone.delete(id);
        Sessions.renderList();
      }, DONE_DOT_TTL) });
    },

    /** Keep the turn's "complete" payload with its done dot until the session is opened. */
    markDoneSummary(id, ev) {
      const done = _recentlyDone.get(id);
      if (done) done.summary = ev;
    },

    /** Drop the done dot; returns its unseen summary (or null). */
    clearDone(id) {
      const done = _recentlyDone.get(id);
      if (!done) return null;
      clearTimeout(done.timer);
      _recentlyDone.delete(id);
      return done.summary;
    },

    /** Remove a session from the list (from session_deleted event). */
    remove(id) {
      const idx = _sessions.findIndex(s => s.id === id);
      if (idx !== -1) {
        const g = _groupOf(_sessions[idx]);
        if (g) g.count = Math.max(0, g.count - 1);
        _sessions.splice(idx, 1);
      }
      // Clean up per-session progress state (timer + DOM + logical state)
      Sessions._deleteProgressState(id);
      _storeDraft(id, "");
      _quoteDrafts.delete(id);
      window.ChatNavigator?.clearBookmarks(id);
    },

    /** Clear project_id from all sessions that belong to a deleted project. */
    clearProjectId(projectId) {
      _sessions.forEach(s => {
        if (s.project_id === projectId) s.project_id = null;
      });
    },

    /** Remove all sessions belonging to a deleted project from local memory. */
    removeByProjectId(projectId) {
      for (let i = _sessions.length - 1; i >= 0; i--) {
        if (_sessions[i].project_id === projectId) {
          window.ChatNavigator?.clearBookmarks(_sessions[i].id);
          _sessions.splice(i, 1);
        }
      }
    },

    /**
     * Public wrapper so Projects.renderSection() can reuse the same item
     * renderer without duplicating session-item DOM/event logic.
     */
    renderSessionItem(container, s) {
      _renderSessionItem(container, s);
    },

    /** Load the next page of older sessions (unified time cursor). */
    async loadMore() {
      if (_loadingMore || !_hasMore) return;
      _loadingMore = true;

      // Save scroll position so the sidebar stays put across the DOM rebuild
      // that renderList() performs (clearing + repopulating the list can reset
      // the container's scrollTop).
      const sidebarList = document.getElementById("sidebar-list");
      const savedScrollTop = sidebarList ? sidebarList.scrollTop : 0;
      Sessions.renderList();

      try {
        const params = new URLSearchParams({ limit: "10", exclude_type: GROUP_SOURCES.join(",") });
        if (_cursor)         { params.set("before", _cursor.before); params.set("before_id", _cursor.before_id); }
        if (_filter.q)       params.set("q",    _filter.q);
        if (_filter.date)    params.set("date", _filter.date);
        if (_filter.type)    params.set("type", _filter.type);

        const res  = await fetch(`/api/sessions?${params}`);
        if (!res.ok) return;
        const data = await res.json();

        (data.sessions || []).forEach(s => {
          if (!_sessions.find(x => x.id === s.id)) _sessions.push(s);
        });
        _hasMore = !!data.has_more;
        if (data.next_cursor) _cursor = data.next_cursor;
        _applyGroupStats(data.groups);
      } catch (e) {
        console.error("loadMore error:", e);
      } finally {
        _loadingMore = false;
        Sessions.renderList();
        // Restore scroll position so the user stays where they were
        if (sidebarList) sidebarList.scrollTop = savedScrollTop;
      }
    },

    /** Group sub-view pagination — independent cursor, does NOT touch the outer
     *  list's `_hasMore` / `loadMore` cursor. Fetches the next page of the
     *  group's sessions (type=<source>) and pushes them into the shared
     *  `_sessions` array (deduped), so WS patch/remove/add keep working
     *  unchanged. Only the sub-view's own cursor + flags advance. Pass
     *  `reset:true` to start over from the newest page (used on entering it). */
    async loadMoreGroup(source, { reset = false } = {}) {
      const group = _groups.get(source);
      if (!group || group.loadingMore) return;
      if (!reset && !group.hasMore) return;
      group.loadingMore = true;
      if (reset) { group.before = null; group.hasMore = false; }

      const sidebarList = document.getElementById("sidebar-list");
      // Entering the sub-view (reset) starts at the top; "load more" keeps position.
      const savedScrollTop = reset ? 0 : (sidebarList ? sidebarList.scrollTop : 0);
      Sessions.renderList();

      try {
        const params = new URLSearchParams({ limit: "10", type: source });
        if (group.before) { params.set("before", group.before.before); params.set("before_id", group.before.before_id); }

        const res  = await fetch(`/api/sessions?${params}`);
        if (!res.ok) return;
        const data = await res.json();

        const rows = data.sessions || [];
        rows.forEach(s => {
          if (!_sessions.find(x => x.id === s.id)) _sessions.push(s);
        });
        if (data.next_cursor) group.before = data.next_cursor;
        group.hasMore = !!data.has_more;
        _applyGroupStats(data.groups);
      } catch (e) {
        console.error("loadMoreGroup error:", e);
      } finally {
        group.loadingMore = false;
        Sessions.renderList();
        if (sidebarList) sidebarList.scrollTop = savedScrollTop;
      }
    },

    /** Commit current filter values, fetch results, and render them into the
     *  search overlay. Never touches the sidebar session list (_sessions). */
    async commitSearch() {
      const qEl    = document.getElementById("session-search-q");
      const dateEl = document.getElementById("session-search-date");
      if (qEl)    _filter.q    = qEl.value.trim();
      if (_searchTypeSelect) _filter.type = _searchTypeSelect.value;
      if (dateEl) _filter.date = dateEl.dataset.value || "";

      const token = ++_searchToken;
      const hasQuery = !!(_filter.q || _filter.date || _filter.type);
      // Empty filter → clear results, show the default hint instead.
      if (!hasQuery) {
        _searchResults = [];
        _searchSplit   = null;
        Sessions._renderSearchResults({ state: "idle" });
        return;
      }

      Sessions._renderSearchResults({ state: "loading" });

      let nextResults = [];
      let nextSplit   = null;

      try {
        const baseParams = new URLSearchParams({ limit: "20" });
        if (_filter.date) baseParams.set("date", _filter.date);
        if (_filter.type) baseParams.set("type", _filter.type);

        if (_filter.q) {
          const pName    = new URLSearchParams(baseParams);
          const pContent = new URLSearchParams(baseParams);
          pName.set("q", _filter.q);    pName.set("q_scope", "name");
          pContent.set("q", _filter.q); pContent.set("q_scope", "content");
          pContent.set("limit", "50");

          const [nameRes, contentRes] = await Promise.all([
            fetch(`/api/sessions?${pName}`),
            fetch(`/api/sessions?${pContent}`),
          ]);
          if (token !== _searchToken) return;
          const nameData    = nameRes.ok    ? await nameRes.json()    : { sessions: [] };
          const contentData = contentRes.ok ? await contentRes.json() : { sessions: [] };
          if (token !== _searchToken) return;

          const nameIds    = new Set();
          const contentIds = new Set();
          (nameData.sessions || []).forEach(s => { nameIds.add(s.id); s._matchVia = "name"; });
          (contentData.sessions || []).forEach(s => {
            if (nameIds.has(s.id)) return;
            contentIds.add(s.id);
            s._matchVia = "content";
          });

          nextResults = [...(nameData.sessions || [])];
          (contentData.sessions || []).forEach(s => { if (!nameIds.has(s.id)) nextResults.push(s); });
          nextSplit   = { nameIds, contentIds, contentLoaded: contentRes.ok };
        } else {
          const res = await fetch(`/api/sessions?${baseParams}`);
          if (token !== _searchToken) return;
          if (!res.ok) return;
          const data = await res.json();
          if (token !== _searchToken) return;
          nextResults = data.sessions || [];
        }

        _searchResults = nextResults;
        _searchSplit   = nextSplit;
      } catch (e) {
        if (token === _searchToken) console.error("commitSearch error:", e);
      } finally {
        if (token === _searchToken) Sessions._renderSearchResults();
      }
    },

    /** Clear a single filter key and re-fetch. */
    async clearFilter(key) {
      _filter[key] = "";
      const ids = { q: "session-search-q", type: "session-search-type", date: "session-search-date" };
      const el  = document.getElementById(ids[key]);
      if (el) {
        if (key === "date") DatePicker.clear(el);
        else if (key === "type" && _searchTypeSelect) _searchTypeSelect.setValue("");
        else el.value = "";
      }
      await Sessions.commitSearch();
    },

    /** Render search results into the overlay's #session-search-results. */
    _renderSearchResults({ state = "results" } = {}) {
      const box = document.getElementById("session-search-results");
      if (!box) return;
      box.innerHTML = "";

      if (state === "idle") {
        const hint = document.createElement("div");
        hint.className = "cmd-palette-hint";
        hint.textContent = I18n.t("sessions.search.hint");
        box.appendChild(hint);
        return;
      }
      if (state === "loading") {
        const ld = document.createElement("div");
        ld.className = "cmd-palette-hint";
        ld.textContent = I18n.t("sessions.search.loading");
        box.appendChild(ld);
        return;
      }

      if (_filter.q && _searchSplit) {
        const { nameIds, contentIds, contentLoaded } = _searchSplit;
        const nameRows    = _searchResults.filter(s => nameIds.has(s.id));
        const contentRows = _searchResults.filter(s => contentIds.has(s.id));

        if (nameRows.length > 0) {
          box.appendChild(_makeSearchHeader(I18n.t("sessions.search.byName", { n: nameRows.length })));
          nameRows.forEach(s => _renderSessionItem(box, s));
        }
        if (contentLoaded) {
          box.appendChild(_makeSearchHeader(I18n.t("sessions.search.byContent", { n: contentRows.length })));
          if (contentRows.length === 0) {
            const empty = document.createElement("div");
            empty.className = "session-empty";
            empty.textContent = I18n.t("sessions.search.contentEmpty");
            box.appendChild(empty);
          } else {
            contentRows.forEach(s => _renderSessionItem(box, s));
          }
        }
        // Only when the content search never ran — it renders its own empty state.
        if (!contentLoaded && nameRows.length === 0 && contentRows.length === 0) {
          const empty = document.createElement("div");
          empty.className = "session-empty";
          empty.textContent = I18n.t("sessions.search.contentEmpty");
          box.appendChild(empty);
        }
      } else if (_searchResults.length === 0) {
        const empty = document.createElement("div");
        empty.className = "session-empty";
        empty.textContent = I18n.t("sessions.search.contentEmpty");
        box.appendChild(empty);
      } else {
        _searchResults.forEach(s => _renderSessionItem(box, s));
      }
    },

    /** Open/close the command-palette search overlay. */
    toggleSearch() {
      _searchOpen = !_searchOpen;
      const overlay = document.getElementById("session-search-overlay");
      const cmdbar  = document.getElementById("header-cmdbar");
      if (!overlay) { _searchOpen = false; return; }

      if (_searchOpen) {
        overlay.hidden = false;
        // Force reflow so the open transition runs from the hidden state.
        void overlay.offsetWidth;
        overlay.classList.add("cmd-palette--open");
        cmdbar && cmdbar.classList.add("active");
        Sessions._renderSearchResults({ state: "idle" });
        const inp = document.getElementById("session-search-q");
        if (inp) setTimeout(() => inp.focus(), 30);
      } else {
        overlay.classList.remove("cmd-palette--open");
        cmdbar && cmdbar.classList.remove("active");
        setTimeout(() => {
          overlay.hidden = true;
          // Reset inputs + filter state so the next open starts clean.
          const qEl = document.getElementById("session-search-q");
          const dEl = document.getElementById("session-search-date");
          if (qEl) qEl.value = "";
          if (dEl) DatePicker.clear(dEl);
          if (_searchTypeSelect) _searchTypeSelect.setValue("");
          const qClear = document.getElementById("btn-search-q-clear");
          if (qClear) qClear.hidden = true;
          _filter.q = _filter.date = _filter.type = "";
          _searchResults = [];
          _searchSplit   = null;
          _searchToken++;   // invalidate any in-flight request
        }, 160);
      }
    },

    // kept for compat
    setTab() {},
    /** @deprecated — use commitSearch */
    async search(patch) {
      Object.assign(_filter, patch);
      await Sessions.commitSearch();
    },

    /** Delete a session via API (called from UI delete button). */
    async deleteSession(id) {
      const s = _sessions.find(s => s.id === id);
      const name = s ? s.name : id;
      const confirmed = await Modal.confirm(I18n.t("sessions.confirmDelete", { name }));
      if (!confirmed) return;

      try {
        const res = await fetch(`/api/sessions/${id}`, { method: "DELETE" });
        if (res.ok) {
          // Optimistically remove from local list immediately without waiting for
          // the WS session_deleted broadcast (handles WS lag or disconnected state).
          Sessions.remove(id);
          if (id === Sessions.activeId) Router.navigate("welcome");
          Sessions.renderList();
          Projects.renderSection();
        } else {
          const data = await res.json().catch(() => ({}));
          console.error("Failed to delete session:", data.error || res.status);
          // If server says not found, remove it from local list anyway to keep UI consistent.
          if (res.status === 404) {
            Sessions.remove(id);
            if (id === Sessions.activeId) Router.navigate("welcome");
            Sessions.renderList();
            Projects.renderSection();
          }
        }
        // Server also broadcasts session_deleted WS event; Sessions.remove() is idempotent
        // so duplicate removal is harmless.
      } catch (err) {
        console.error("Delete session error:", err);
      }
    },

    /** Fork a session — creates a copy with the same history and working dir. */
    async fork(sessionId) {
      try {
        const res = await fetch(`/api/sessions/${sessionId}/fork`, { method: "POST" });
        if (!res.ok) {
          const data = await res.json().catch(() => ({}));
          console.error("Fork session failed:", data.error || res.status);
          return;
        }
        const data = await res.json();
        if (data.session) {
          Sessions.add(data.session);
          Sessions.renderList();
          Sessions.select(data.session.id);
        }
      } catch (err) {
        console.error("Fork session error:", err);
      }
    },

    // ── Selection ─────────────────────────────────────────────────────────
    //
    // Panel switching is handled by Router — Sessions only manages state.

    /** Navigate to a session. Delegates panel switching to Router. */
    select(id) {
      const s = _sessions.find(s => s.id === id) || _searchResults.find(s => s.id === id);
      if (!s) return;
      if (_searchOpen) Sessions.toggleSearch();   // close palette on pick
      Router.navigate("session", { id });
    },

    /** Seed a composer draft for `id`. Router uses this for #session/<id>?prompt=…
     *  links, so the text rides the same restore path as a draft the user typed
     *  and is never submitted on its own. */
    setDraft(id, text) {
      _storeDraft(id, text);
    },

    /** Deselect active session and go to welcome screen. */
    deselect() {
      _cacheActiveMessages();
      _activeId = null;
      WS.setSubscribedSession(null);
      Router.navigate("welcome");
    },

    // ── Router interface ──────────────────────────────────────────────────
    // These methods are called exclusively by Router._apply() to mutate
    // session state as part of a coordinated view transition. They must NOT
    // trigger further Router.navigate() calls to avoid infinite loops.

    /** Set _activeId directly (called by Router when activating a session). */
    _setActiveId(id) {
      const oldId = _activeId;
      _activeId = id;
      const summary = Sessions.clearDone(id);
      _unseenSummary = summary ? { id, ev: summary } : null;
      // Cancel any pending "all done" hide timer from the previous session —
      // it shouldn't fire on the new one.
      if (Sessions._todoClearTimer) {
        clearTimeout(Sessions._todoClearTimer);
        Sessions._todoClearTimer = null;
        // Clear the stale "all done" snapshot so switching back later doesn't
        // show a stuck finished list that never auto-hides.
        if (oldId) Sessions._sessionTodos[oldId] = [];
      }
      const input = $("user-input");
      if (input) {
        Composer.setText(input, _readDraft(id));
      }
      const draft = _attachmentDrafts.get(id);
      if (draft) {
        _pendingImages.push(...draft.images);
        _pendingFiles.push(...draft.files);
        _attachmentDrafts.delete(id);
      } else {
        _pendingImages.length = 0;
        _pendingFiles.length  = 0;
      }
      _renderAttachmentPreviews();
      if (typeof QuoteSelect !== "undefined") QuoteSelect.restore(_quoteDrafts.get(id) || []);
      // Reconcile todos against the authoritative server snapshot. WS
      // todo_update is fire-and-forget — a broadcast lost mid-complete
      // (e.g. a WS hiccup while completing the last task) would otherwise
      // leave the panel stuck on a stale state forever. _refreshTodos always
      // hits the snapshot endpoint so the panel self-heals on switch.
      Sessions._refreshTodos(id);
      Sessions._renderTodoPanel();
    },

    /** Restore cached messages for a session into the #messages container. */
    _restoreMessagesPublic(id) {
      _restoreMessages(id);
    },

    /** Cache messages + clear activeId without touching panel visibility.
     *  Called by Router before switching away from a session view.
     *  Pass `render: false` when the caller renders the sidebar itself. */
    _cacheActiveAndDeselect({ render = true } = {}) {
      _cacheActiveMessages();
      if (typeof QuoteSelect !== "undefined") QuoteSelect.dismiss();
      if (_activeId) {
        const input = $("user-input");
        if (input) _storeDraft(_activeId, Composer.text(input));
        _attachmentDrafts.set(_activeId, { images: _pendingImages.splice(0), files: _pendingFiles.splice(0) });
        if (typeof QuoteSelect !== "undefined") _quoteDrafts.set(_activeId, QuoteSelect.list());
        _renderAttachmentPreviews();
        Sessions._detachProgressUI(_activeId);
      }
      _activeId = null;
      Sessions._renderTodoPanel();
      WS.setSubscribedSession(null);
      if (render) Sessions.renderList();
    },

    // ── Rendering ─────────────────────────────────────────────────────────

    renderList({ scrollToActive = false } = {}) {
      // Sort helper: pinned first, then most-recently-active by updated_at
      const byPinnedAndTime = (a, b) => {
        // Pinned sessions always come first
        if (a.pinned && !b.pinned) return -1;
        if (!a.pinned && b.pinned) return 1;
        // Within same pinned status, sort by last activity (newest first)
        const ta = a.updated_at || a.created_at;
        const tb = b.updated_at || b.created_at;
        // Same-second ties follow the server's id order so arrival order can't reshuffle rows.
        return (new Date(tb || 0) - new Date(ta || 0)) || (a.id < b.id ? 1 : a.id > b.id ? -1 : 0);
      };

      // ── Sidebar list always shows the full session set, sorted ───────
      // Search/filter no longer touches this list — it lives in the overlay.
      // Sessions assigned to a project are shown in the project section below.
      const visible = [..._sessions]
        .filter(s => !s.project_id)
        .sort(byPinnedAndTime);

      // ── Fold grouped sources (cron / ext) out of the main list ────────
      _updateChatHeader(_groupView);

      const list = $("session-list");
      // A session switch changes nothing but the active row, and rebuilding
      // the whole list is a visible repaint in WebKit (Safari flickers on it).
      // Compare a content signature first; when it matches, only move the
      // highlight and keep the existing DOM. Group dots are computed up front:
      // their rows live outside `visible`, so they only enter the signature
      // through the group part.
      const groupDots = _groupDotStatuses(visible);
      const signature = _listSignatureFor(visible, groupDots);
      if (signature === _listSignature) {
        _syncActiveRow(list);
        if (scrollToActive) _revealActiveRow(list);
        return;
      }
      _listSignature = signature;
      list.innerHTML = "";

      if (_groupView) {
        // We never call the outer loadMore() here, so the outer list's cursor
        // is left untouched. While the first page is in flight and nothing is
        // loaded yet, show a loading placeholder instead of the empty state.
        const rows = visible.filter(s => s.source === _groupView);
        if (rows.length === 0 && _groups.get(_groupView).loadingMore) {
          list.innerHTML = `<div class="session-empty">${I18n.t("sessions.groupLoading")}</div>`;
          // The placeholder isn't described by the signature — force the next
          // render to rebuild even when the data hasn't changed yet.
          _listSignature = null;
          return;
        }
        rows.forEach(s => _renderSessionItem(list, s));
      } else {
        // Each non-empty group gets one virtual entry, positioned by its latest
        // activity: walk the ungrouped rows newest-first and flush any entry
        // that is newer than the row about to be rendered.
        const pending = GROUP_SOURCES
          .filter(source => _groups.get(source).count > 0)
          .sort((a, b) => (_groups.get(b).latestUpdatedAt || "").localeCompare(_groups.get(a).latestUpdatedAt || ""));

        const shouldFlush = (source, s) => {
          const latest = _groups.get(source).latestUpdatedAt;
          if (!latest || s.pinned) return false;
          const t = s.updated_at || s.created_at;
          return !t || t < latest;
        };
        const renderGroup = source => {
          _renderGroupItem(list, source, _groups.get(source).count, groupDots.get(source));
        };

        visible.filter(s => !_groups.has(s.source)).forEach(s => {
          while (pending.length && shouldFlush(pending[0], s)) renderGroup(pending.shift());
          _renderSessionItem(list, s);
        });
        // Only append leftovers at the bottom when all pages are exhausted;
        // otherwise an entry would show prematurely on the first page even
        // though its time position is several pages deeper.
        if (!_hasMore) pending.forEach(renderGroup);
      }
      if (list.children.length === 0) {
        list.innerHTML = `<div class="session-empty">${I18n.t("sessions.empty")}</div>`;
      }

      if (_groupView) {
        if (_groups.get(_groupView).hasMore) list.appendChild(_makeLoadMoreBtn(_groupView));
      } else if (_hasMore) {
        list.appendChild(_makeLoadMoreBtn());
      }

      // Scroll the active session into view ONLY when the caller explicitly
      // asks for it (i.e. the user just activated/switched to this session).
      // Plain re-renders triggered by content updates (status/cost/task changes
      // streamed in while an agent runs) must NOT move the sidebar — otherwise
      // they yank the list back to the active row and interrupt the user who
      // has scrolled away to browse other sessions.
      if (scrollToActive) _revealActiveRow(list);
    },

    /** Show rename modal and update session name. */
    async _startRename(sessionId, nameDiv, currentName) {
      const newName = await Modal.rename(currentName);
      if (!newName || newName === currentName) return;

      try {
        const res = await fetch(`/api/sessions/${sessionId}`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ name: newName })
        });
        if (res.ok) {
          Sessions.patch(sessionId, { name: newName });
          Sessions.renderList();
          Projects.renderSection();
        } else {
          console.error("Rename failed:", await res.text());
        }
      } catch (err) {
        console.error("Rename error:", err);
      }
    },

    /** Archive-box icon (shared by both session menus). */
    _iconArchive() {
      return `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="4" width="20" height="5" rx="1"/><path d="M4 9v10a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9"/><line x1="10" y1="14" x2="14" y2="14"/></svg>`;
    },

    /** Unarchive icon — the same box with an up arrow. */
    _iconUnarchive() {
      return `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="2" y="4" width="20" height="5" rx="1"/><path d="M4 9v10a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9"/><polyline points="9 15 12 12 15 15"/><line x1="12" y1="12" x2="12" y2="18"/></svg>`;
    },

    /** Show right-click context menu for a session item. */
    _showContextMenu(e, session) {
      Sessions._closeContextMenu();
      Sessions._closeActionsMenu();

      const iconFork = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><line x1="6" y1="3" x2="6" y2="15"/><circle cx="18" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M18 9a9 9 0 0 1-9 9"/></svg>`;
      const archived = !!session.archived_at;

      const menu = document.createElement("div");
      menu.className = "session-context-menu";
      menu.innerHTML = `
        <div class="session-actions-menu-item" data-action="fork">
          <span class="session-actions-menu-icon">${iconFork}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t("sessions.actions.fork"))}</span>
        </div>
        <div class="session-actions-menu-item" data-action="${archived ? "unarchive" : "archive"}">
          <span class="session-actions-menu-icon">${archived ? Sessions._iconUnarchive() : Sessions._iconArchive()}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t(archived ? "sessions.actions.unarchive" : "sessions.actions.archive"))}</span>
        </div>
      `;

      document.body.appendChild(menu);
      menu.style.position = "fixed";
      menu.style.top = e.clientY + "px";
      menu.style.left = e.clientX + "px";
      // Keep menu within viewport
      requestAnimationFrame(() => {
        const r = menu.getBoundingClientRect();
        if (r.right > window.innerWidth)  menu.style.left = (window.innerWidth - r.width - 8) + "px";
        if (r.bottom > window.innerHeight) menu.style.top = (window.innerHeight - r.height - 8) + "px";
      });

      menu.addEventListener("click", async (ev) => {
        const item = ev.target.closest(".session-actions-menu-item");
        if (!item) return;
        const action = item.dataset.action;
        Sessions._closeContextMenu();
        if (action === "fork") {
          await Sessions.fork(session.id);
        } else if (action === "archive") {
          await Sessions.setArchived(session.id, true);
        } else if (action === "unarchive") {
          await Sessions.setArchived(session.id, false);
        }
      });

      setTimeout(() => {
        document.addEventListener("click", Sessions._closeContextMenu, { once: true });
        document.addEventListener("contextmenu", Sessions._closeContextMenu, { once: true });
      }, 0);
    },

    _closeContextMenu() {
      const existing = document.querySelector(".session-context-menu");
      if (existing) existing.remove();
    },

    /** Show actions menu (pin/rename/delete) next to the actions button. */
    _showActionsMenu(button, session) {
      Sessions._closeActionsMenu();

      const iconPin = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="transform:rotate(45deg);display:block"><path d="M12 17v5"/><path d="M9 10.76a2 2 0 0 1-1.11 1.79l-1.78.9A2 2 0 0 0 5 15.24V16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-.76a2 2 0 0 0-1.11-1.79l-1.78-.9A2 2 0 0 1 15 10.76V7a1 1 0 0 1 1-1 2 2 0 0 0 0-4H8a2 2 0 0 0 0 4 1 1 0 0 1 1 1z"/></svg>`;
      const iconFork = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><line x1="6" y1="3" x2="6" y2="15"/><circle cx="18" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M18 9a9 9 0 0 1-9 9"/></svg>`;
      const iconCopy = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect width="14" height="14" x="8" y="8" rx="2" ry="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/></svg>`;
      const iconRename = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 20h9"/><path d="M16.5 3.5a2.121 2.121 0 1 1 3 3L7 19l-4 1 1-4z"/></svg>`;
      const iconTrash = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6h18"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/><line x1="10" y1="11" x2="10" y2="17"/><line x1="14" y1="11" x2="14" y2="17"/></svg>`;
      const iconMoveToProject = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/><path d="M8 13h8"/><path d="m13 10 3 3-3 3"/></svg>`;
      const iconChevronRight = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polyline points="9 18 15 12 9 6"/></svg>`;
      const iconFolderPlus = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/><line x1="12" y1="11" x2="12" y2="17"/><line x1="9" y1="14" x2="15" y2="14"/></svg>`;
      const iconRemoveFromProject = `<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/><path d="M5 13h8"/><path d="m8 10 -3 3 3 3"/></svg>`;

      const pinLabel = session.pinned ? I18n.t("sessions.actions.unpin") : I18n.t("sessions.actions.pin");
      const pinItemHtml = `
        <div class="session-actions-menu-item" data-action="pin">
          <span class="session-actions-menu-icon">${iconPin}</span>
          <span class="session-actions-menu-label">${escapeHtml(pinLabel)}</span>
        </div>`;

      const isArchived = !!session.archived_at;
      const archiveItemHtml = `
        <div class="session-actions-menu-item" data-action="${isArchived ? "unarchive" : "archive"}">
          <span class="session-actions-menu-icon">${isArchived ? Sessions._iconUnarchive() : Sessions._iconArchive()}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t(isArchived ? "sessions.actions.unarchive" : "sessions.actions.archive"))}</span>
        </div>`;

      const removeFromProjectItemHtml = session.project_id ? `
        <div class="session-actions-menu-item" data-action="removeFromProject">
          <span class="session-actions-menu-icon">${iconRemoveFromProject}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t("sessions.actions.removeFromProject"))}</span>
        </div>` : "";

      const projects = Projects.all();
      let submenuItemsHtml = "";
      if (projects.length === 0) {
        submenuItemsHtml = `<div class="session-actions-submenu-hint">${escapeHtml(I18n.t("sessions.moveToProject.noProjects"))}</div>`;
      } else {
        submenuItemsHtml = projects.map(p => {
          const colorAttr = p.color ? ` style="color:${escapeHtml(p.color)}"` : "";
          const projectIcon = Projects.getIconSvg(p.icon || "folder", 14);
          const isSelected = session.project_id === p.id;
          const check = isSelected ? `<span class="session-actions-submenu-check">\u2713</span>` : "";
          return `<div class="session-actions-submenu-item${isSelected ? " selected" : ""}" data-project-id="${escapeHtml(String(p.id))}">
            <span class="session-actions-submenu-icon"${colorAttr}>${projectIcon}</span>
            <span class="session-actions-submenu-label">${escapeHtml(p.name)}</span>
            ${check}
          </div>`;
        }).join("");
      }

      const menu = document.createElement("div");
      menu.className = "session-actions-menu";
      menu.dataset.sessionId = session.id;
      menu.innerHTML = `
        <div class="session-actions-menu-item" data-action="fork">
          <span class="session-actions-menu-icon">${iconFork}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t("sessions.actions.fork"))}</span>
        </div>
        <div class="session-actions-menu-item" data-action="copyId">
          <span class="session-actions-menu-icon">${iconCopy}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t("sessions.actions.copyId"))}</span>
        </div>
        ${pinItemHtml}
        <div class="session-actions-menu-item" data-action="rename">
          <span class="session-actions-menu-icon">${iconRename}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t("sessions.actions.rename"))}</span>
        </div>
        ${removeFromProjectItemHtml}
        <div class="session-actions-menu-item session-actions-menu-item--has-submenu" data-action="moveToProject">
          <span class="session-actions-menu-icon">${iconMoveToProject}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t("sessions.actions.moveToProject"))}</span>
          <span class="session-actions-menu-arrow">${iconChevronRight}</span>
        </div>
        <div class="session-actions-submenu" style="display:none">
          ${submenuItemsHtml}
          ${projects.length > 0 ? '<div class="session-actions-submenu-divider"></div>' : ''}
          <div class="session-actions-submenu-item" data-action="newProject">
            <span class="session-actions-submenu-icon">${iconFolderPlus}</span>
            <span class="session-actions-submenu-label">${escapeHtml(I18n.t("sessions.moveToProject.newProject"))}</span>
          </div>
        </div>
        <div class="session-actions-menu-divider"></div>
        ${archiveItemHtml}
        <div class="session-actions-menu-item session-actions-menu-item--danger" data-action="delete">
          <span class="session-actions-menu-icon">${iconTrash}</span>
          <span class="session-actions-menu-label">${escapeHtml(I18n.t("sessions.actions.delete"))}</span>
        </div>
      `;

      document.body.appendChild(menu);
      const rect = button.getBoundingClientRect();
      menu.style.position = "fixed";
      menu.style.top = rect.top + "px";
      menu.style.left = (rect.right + 8) + "px";

      requestAnimationFrame(() => {
        const r = menu.getBoundingClientRect();
        if (r.bottom > window.innerHeight) menu.style.top = Math.max(8, window.innerHeight - r.height - 8) + "px";
        if (r.right > window.innerWidth) menu.style.left = Math.max(8, window.innerWidth - r.width - 8) + "px";
      });

      const submenu = menu.querySelector(".session-actions-submenu");
      const moveItem = menu.querySelector('[data-action="moveToProject"]');
      let submenuTimer = null;

      const _showSubmenu = () => {
        clearTimeout(submenuTimer);
        moveItem.classList.add("active");
        submenu.style.position = "fixed";
        submenu.style.display = "block";
        const menuRect = menu.getBoundingClientRect();
        const itemRect = moveItem.getBoundingClientRect();
        const subRect = submenu.getBoundingClientRect();
        submenu.style.top = itemRect.top + "px";
        let left = menuRect.right;
        if (left + subRect.width > window.innerWidth - 8) {
          left = menuRect.left - subRect.width;
        }
        submenu.style.left = left + "px";
        if (itemRect.top + subRect.height > window.innerHeight - 8) {
          submenu.style.top = Math.max(8, window.innerHeight - subRect.height - 8) + "px";
        }
      };

      const _hideSubmenu = () => {
        submenuTimer = setTimeout(() => {
          submenu.style.display = "none";
          moveItem.classList.remove("active");
        }, 200);
      };

      moveItem.addEventListener("mouseenter", _showSubmenu);
      moveItem.addEventListener("mouseleave", _hideSubmenu);
      submenu.addEventListener("mouseenter", () => clearTimeout(submenuTimer));
      submenu.addEventListener("mouseleave", _hideSubmenu);

      menu.querySelectorAll(".session-actions-menu-item:not(.session-actions-menu-item--has-submenu)").forEach(item => {
        item.addEventListener("mouseenter", () => {
          clearTimeout(submenuTimer);
          submenu.style.display = "none";
          moveItem.classList.remove("active");
        });
      });

      menu.addEventListener("click", async (e) => {
        const subItem = e.target.closest(".session-actions-submenu-item");
        if (subItem) {
          Sessions._closeActionsMenu();
          if (subItem.dataset.action === "newProject") {
            window.mobileCloseSidebar?.();
            const project = await Projects.promptCreate();
            if (project) {
              await Projects.moveSession(session.id, project.id);
              Projects.expand(project.id);
            }
          } else if (subItem.dataset.projectId) {
            await Projects.moveSession(session.id, subItem.dataset.projectId);
            Projects.expand(subItem.dataset.projectId);
          }
          return;
        }

        const item = e.target.closest(".session-actions-menu-item");
        if (!item) return;
        if (item.dataset.action === "moveToProject") return;

        const action = item.dataset.action;
        Sessions._closeActionsMenu();

        if (action === "fork") {
          await Sessions.fork(session.id);
        } else if (action === "copyId") {
          const done = ok => {
            if (ok) Modal.toast(I18n.t("sessions.actions.copyIdDone"), "success");
          };
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(session.id).then(
              () => done(true),
              () => _legacyCopy(session.id, done)
            );
          } else {
            _legacyCopy(session.id, done);
          }
        } else if (action === "pin") {
          await Sessions.togglePin(session.id);
        } else if (action === "removeFromProject") {
          window.mobileCloseSidebar?.();
          await Projects.moveSession(session.id, null);
        } else if (action === "rename") {
          window.mobileCloseSidebar?.();
          const sessionItem = document.querySelector(`.session-item[data-session-id="${session.id}"]`);
          if (sessionItem) {
            const nameDiv = sessionItem.querySelector(".session-name");
            Sessions._startRename(session.id, nameDiv, session.name);
          }
        } else if (action === "delete") {
          window.mobileCloseSidebar?.();
          await Sessions.deleteSession(session.id);
        } else if (action === "archive") {
          await Sessions.setArchived(session.id, true);
        } else if (action === "unarchive") {
          await Sessions.setArchived(session.id, false);
        }
      });

      setTimeout(() => {
        document.addEventListener("click", Sessions._closeActionsMenu, { once: true });
      }, 0);

      menu._isSessionActionsMenu = true;
    },

    /** Close the actions menu if open. */
    _closeActionsMenu() {
      const existing = document.querySelector(".session-actions-menu");
      if (existing) existing.remove();
    },

    /** Toggle pin status of a session. */
    async togglePin(sessionId) {
      const session = _sessions.find(s => s.id === sessionId);
      if (!session) return;

      const newPinnedState = !session.pinned;

      try {
        const res = await fetch(`/api/sessions/${sessionId}`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ pinned: newPinnedState })
        });

        if (res.ok) {
          // Update local state
          session.pinned = newPinnedState;
          Sessions.renderList();
          Projects.renderSection();
        } else {
          console.error("Toggle pin failed:", await res.text());
        }
      } catch (err) {
        console.error("Toggle pin error:", err);
      }
    },

    /** Delete a session after confirmation. */
    async deleteSession(sessionId) {
      const session = _sessions.find(s => s.id === sessionId);
      if (!session) return;

      const confirmed = await Modal.confirm(
        I18n.t("sessions.confirmDelete", { name: session.name })
      );
      if (!confirmed) return;

      try {
        const res = await fetch(`/api/sessions/${sessionId}`, { method: "DELETE" });
        if (res.ok) {
          Sessions.remove(sessionId);
          Sessions.renderList();
          Projects.renderSection();
          Trash.refreshIfShown();
          // If deleted session was active, switch to welcome
          if (sessionId === _activeId) {
            Router.navigate("welcome");
          }
        } else {
          console.error("Delete failed:", await res.text());
        }
      } catch (err) {
        console.error("Delete error:", err);
      }
    },

    /**
     * Archive (`archived === true`) or unarchive a session. Archived chats leave
     * the sidebar and every project list, and land on the Archived chats page.
     */
    async setArchived(sessionId, archived) {
      const session = _sessions.find(s => s.id === sessionId) || { id: sessionId };
      const name = session.name || String(sessionId).slice(0, 8);

      if (archived) {
        const confirmed = await Modal.confirm(I18n.t("archive.confirmArchive", { name }));
        if (!confirmed) return false;
      }

      const res = archived
        ? await Archive.archiveSession(session)
        : await Archive.unarchive(session);

      if (!res || !res.ok) {
        Modal.toast(I18n.t("archive.actionFail", { msg: (res && res.error) || "" }), "error");
        return false;
      }

      if (archived) {
        // An archived chat can no longer be the active one.
        if (sessionId === _activeId) Router.navigate("welcome");
        Modal.toast(I18n.t("archive.archived", { name }), "success", {
          action: {
            label: I18n.t("archive.undo"),
            onClick: async () => {
              const back = await Archive.unarchive(session);
              if (back && back.ok) {
                Modal.toast(I18n.t("archive.unarchived", { name }), "success", {
                  action: {
                    label: I18n.t("archive.unarchivedAction"),
                    onClick: () => Sessions.select(sessionId),
                  },
                });
              } else {
                Modal.toast(I18n.t("archive.actionFail", { msg: "" }), "error");
              }
            },
          },
        });
      } else {
        Modal.toast(I18n.t("archive.unarchived", { name }), "success", {
          action: {
            label: I18n.t("archive.unarchivedAction"),
            onClick: () => Sessions.select(sessionId),
          },
        });
      }
      return true;
    },

    updateInputBehavior: _updateInputBehavior,

    updateStatusBar(status) {
      _updateInputBehavior(status);
      // chat-header was removed; status text is now shown in the bottom session-info-bar (#sib-status).
      // Here we update controls whose availability follows the active session status.
      const interrupt = $("btn-interrupt");
      if (interrupt) interrupt.style.display = status === "running" ? "" : "none";
      _refreshEditButtons(RenderTarget.outer(), status);

      // Swap input placeholder so the user knows they can still send extra
      // info while the agent is working.
      const inp = $("user-input");
      if (inp) {
        const mobile = window.innerWidth <= 768;
        let key = _hasPendingFeedback() ? "chat.input.placeholderFeedback" : status === "running"
          ? (mobile ? "chat.input.placeholderRunningMobile" : "chat.input.placeholderRunning")
          : (mobile ? "chat.input.placeholderMobile"        : "chat.input.placeholder");
        if (window.CLACKY_CHAT_ONLY && key === "chat.input.placeholder") key = "chat.input.placeholderChatOnly";
        inp.setAttribute("data-i18n-placeholder", key);
        Composer.setPlaceholder(inp, I18n.t(key));
      }
    },

    /**
     * Render the active session's title in the top header, right of the
     * sidebar divider (#header-session-title). Called on every session switch
     * and on session_update so renames and freshly generated titles land
     * immediately. Pass null to clear it — the header is shared by all views.
     */
    updateChatHeader(s) {
      const el = $("header-session-title");
      if (!el) return;
      let title = s ? _sessionDisplayName(s).text : "";
      // Chat-only visitors get a fresh "Session N" placeholder on every load
      // and the server renames it from the first message — keep the header
      // clean until the conversation has actually started.
      if (window.CLACKY_CHAT_ONLY === true && /^Session \d+$/.test(title)) title = "";
      el.textContent = title;
      el.title = title;
      el.hidden = !title;
    },

    /**
     * One-shot hint for the info-bar model name — the fastest way to switch
     * models once a session is open. Skipped when the bar is hidden because
     * the anchor would have no box to point at.
     */
    _maybeShowModelTip(anchor) {
      if (_modelTipOffered || !anchor || typeof HintTip === "undefined") return;
      if (anchor.getBoundingClientRect().width === 0) return;
      _modelTipOffered = true;
      HintTip.attach({
        anchor: anchor,
        i18nKey: "sib.model.tip",
        storageKey: "clacky-model-tip-dismissed",
        delay: 1200,
      });
    },

    /** Update the session info bar below the chat header with current session metadata. */
    updateInfoBar(s) {
      this._lastSession = s;
      if (Clacky.Workspace) Clacky.Workspace.onSession(s);
      if (!s) {
        // Hide all spans when no session. Fields that own a static caret (dir,
        // mode) keep their markup and only blank the text node.
        ["sib-id", "sib-status", "sib-model", "sib-cost"].forEach(id => {
          const el = $(id); if (el) el.textContent = "";
        });
        ["sib-dir-text", "sib-mode-text"].forEach(id => {
          const el = $(id); if (el) el.textContent = "";
        });
        const sibIdEl = $("sib-id");
        if (sibIdEl) delete sibIdEl.dataset.sessionId;
        const actionsDd = $("sib-actions-dropdown");
        if (actionsDd) actionsDd.style.display = "none";
        const bar = $("session-info-bar");
        if (bar) bar.style.display = "none";
        return;
      }

      // Status dot + text — first
      const sibStatus = $("sib-status");
      if (sibStatus) {
        const st = _hasPendingFeedback() ? "awaiting_feedback" : (s.status || "idle");
        const labelKey = `sib.status.${st}`;
        const label = I18n.t(labelKey);
        sibStatus.innerHTML = `<span class="sib-dot"></span>${escapeHtml(label === labelKey ? st : label)}`;
        sibStatus.className = `sib-status-${st}`;
        sibStatus.setAttribute("data-tooltip", I18n.t("sib.status.tooltip"));
      }

      // Session ID label — shows localised "Session file" label with short hash suffix.
      // The span itself is the click trigger for the session actions dropdown (download, etc.).
      const sibId = $("sib-id");
      if (sibId) {
        const shortHash = s.id ? s.id.slice(0, 8) : "";
        const lp = I18n.lang() === "zh" ? "（" : " (";
        const rp = I18n.lang() === "zh" ? "）" : ")";
        sibId.textContent = shortHash
          ? `${I18n.t("sib.id.label")}${lp}${shortHash}${rp}`
          : I18n.t("sib.id.label");
        if (s.id) {
          sibId.dataset.sessionId = s.id;
        } else {
          delete sibId.dataset.sessionId;
        }
      }

      // Working dir — show a compacted path (middle-ellipsised), full path in title.
      // The caret lives in the markup, so only the inner text node is rewritten.
      const sibDir = $("sib-dir");
      const sibDirText = $("sib-dir-text");
      if (sibDir && sibDirText) {
        sibDirText.textContent = s.working_dir ? _compactWorkingDir(s.working_dir) : "";
        sibDir.hidden = !s.working_dir;
        if (s.working_dir) {
          sibDir.dataset.workingDir = s.working_dir;
          sibDir.dataset.sessionId = s.id;
        } else {
          delete sibDir.dataset.workingDir;
        }
      }

      // Permission mode — ordinary Web sessions default to confirm_all.
      const sibMode = $("sib-mode");
      const sibModeText = $("sib-mode-text");
      const sibSepAfterMode = document.querySelector(".sib-sep-after-mode");
      if (sibMode && sibModeText) {
        const mode = s.permission_mode || "confirm_all";
        sibModeText.textContent = I18n.t(`sib.mode.${mode}`);
        document.querySelectorAll("[data-permission-mode]").forEach(option => {
          option.setAttribute("aria-checked", String(option.dataset.permissionMode === mode));
        });
        if (sibMode.dataset.sessionId !== s.id) {
          $("sib-mode-menu").hidden = true;
          sibMode.classList.remove("is-open");
          sibMode.setAttribute("aria-expanded", "false");
        }
        sibMode.dataset.sessionId = s.id;
        sibMode.disabled = false;
        sibMode.setAttribute("data-tooltip", I18n.t("sib.mode.tooltip"));
        sibMode.style.display = "";
      }
      if (sibSepAfterMode) {
        sibSepAfterMode.style.display = "";
      }

      // Model — hide wrap entirely if empty
      const sibModelWrap = $("sib-model-wrap");
      const sibModel = $("sib-model");
      if (sibModel) {
        const subModel = s.sub_model;
        const cardModel = s.card_model;
        const display = subModel
          ? `${subModel}`
          : (s.model || "");
        // Same vendor badge as the dropdown rows, so the bar reads as the
        // same object the user just picked from.
        // Reasoning rides inside the model pill as a small tag; its control
        // lives in the model dropdown. Models with no reasoning control get
        // no stops and therefore no tag.
        const eff = (s.reasoning_effort || "off").toLowerCase();
        const rsnLevels = Array.isArray(s.reasoning_levels) ? s.reasoning_levels : [];
        const rsnOff = s.reasoning_off || "omit";
        sibModel.textContent = "";
        if (display) {
          sibModel.appendChild(ModelPicker.vendorBadge(display));
          sibModel.appendChild(document.createTextNode(display));
          if (rsnLevels.length > 1) sibModel.appendChild(ModelPicker.reasoningChip(rsnLevels, eff, rsnOff));
          sibModel.appendChild(ModelPicker.caret());
        }
        sibModel.dataset.reasoningEffort = eff;
        sibModel.dataset.reasoningLevels = JSON.stringify(rsnLevels);
        sibModel.dataset.reasoningOff = rsnOff;
        sibModel.dataset.sessionId = s.id;
        if (s.model_id) {
          sibModel.dataset.modelId = s.model_id;
        } else {
          delete sibModel.dataset.modelId;
        }
        if (cardModel) sibModel.dataset.cardModel = cardModel; else delete sibModel.dataset.cardModel;
        if (subModel) sibModel.dataset.subModel = subModel; else delete sibModel.dataset.subModel;
        sibModel.dataset.subModelOptions = JSON.stringify(s.sub_model_options || []);
        sibModel.classList.toggle("sib-model-no-subs", (s.sub_model_options || []).length <= 1);
        const busy = s.status === "running";
        sibModel.classList.toggle("sib-model-disabled", busy);
        sibModel.setAttribute("data-tooltip", busy
          ? I18n.t("sib.model.tooltip.busy")
          : I18n.t("sib.model.tooltip"));
      }
      if (sibModelWrap) sibModelWrap.style.display = s.model ? "" : "none";

      // Latency signal — read from s.latest_latency (populated by:
      //   - HTTP /api/sessions → session_registry#list (from agent.latest_latency)
      //   - WS session_update events patched by app.js
      // Hidden entirely when no latency recorded yet (fresh session, or old
      // pre-feature sessions that have never made an LLM call this run).
      this._renderSignal(s.latest_latency);

      // Cost — show N/A when pricing is unknown (estimated)
      const sibCost = $("sib-cost");
      if (sibCost) {
        if (s.cost_source && s.cost_source !== "estimated") {
          const symbol = typeof Billing !== "undefined" ? Billing.getCurrencySymbol() : "$";
          const cost = typeof Billing !== "undefined" ? Billing.convertCost(s.total_cost || 0) : (s.total_cost || 0);
          sibCost.textContent = `${symbol}${cost.toFixed(2)}`;
        } else {
          sibCost.textContent = "N/A";
        }
        sibCost.setAttribute("data-tooltip", I18n.t("sib.cost.tooltip"));
      }

      const bar = $("session-info-bar");
      if (bar) bar.style.display = "flex";

      this._maybeShowModelTip(sibModel);
    },

    /** Render the 4-bar latency signal next to the model name in the status bar.
     *
     *  @param {Object|null} lat   latency metrics from agent.latest_latency
     *                              shape: { ttft_ms, duration_ms, output_tokens, tps, model, streaming }
     *
     *  Visibility: hidden whenever lat is falsy (no measurement yet). Never
     *  renders a "loading" state — we would rather show nothing than a stale or
     *  misleading number.
     *
     *  Signal thresholds (TTFT):
     *    Note: this is measured over the WHOLE non-streaming response (we
     *    don't have a real TTFT yet — the server returns one completed body),
     *    so for a large generation — "write me a 2000-line snake game" — the
     *    number naturally balloons. Thresholds below are tuned to that reality:
     *    60s is considered NORMAL, 120s is slow, beyond that we flag bad.
     *
     *    ≤ 2000  ms → 4 bars, green, "⚡" fast
     *    ≤ 60000 ms → 3 bars, green, normal
     *    ≤ 120000 ms → 2 bars, amber, slow
     *    >  120000 ms → 1 bar, red,   very slow
     *
     *  Hover tooltip: built from the latency hash — full breakdown for power
     *  users; the compact inline text is just "1.2s" style for scannability.
     */
    _renderSignal(lat) {
      const wrap = $("sib-signal-wrap");
      const sep  = document.querySelector(".sib-sep-after-signal");
      const el   = $("sib-signal");
      if (!wrap || !el) return;

      if (!lat || !lat.ttft_ms) {
        wrap.style.display = "none";
        if (sep) sep.style.display = "none";
        return;
      }

      const ttft = Number(lat.ttft_ms) || 0;
      let bars, level;
      if      (ttft <= 2000)   { bars = 4; level = "ok";    }
      else if (ttft <= 60000)  { bars = 3; level = "ok";    }
      else if (ttft <= 120000) { bars = 2; level = "warn";  }
      else                     { bars = 1; level = "bad";   }

      // Paint bars: active ones get .on, others stay dim
      el.querySelectorAll(".sig-bars i").forEach((bar, i) => {
        bar.classList.toggle("on", i < bars);
      });
      el.className = `sib-signal-clickable sib-signal-${level}`;

      // Inline text: just the TTFT in human-friendly units
      const ttftStr = ttft >= 1000 ? (ttft / 1000).toFixed(1) + "s" : ttft + "ms";
      const text = el.querySelector(".sig-text");
      if (text) text.textContent = ttftStr;

      // Tooltip: full metrics breakdown
      const parts = [I18n.t("sib.signal.ttft", { v: ttftStr })];
      if (lat.duration_ms && lat.duration_ms !== ttft) {
        const durStr = lat.duration_ms >= 1000
          ? (lat.duration_ms / 1000).toFixed(1) + "s"
          : lat.duration_ms + "ms";
        parts.push(I18n.t("sib.signal.total", { v: durStr }));
      }
      if (lat.tps) parts.push(I18n.t("sib.signal.tps", { v: lat.tps }));
      if (lat.output_tokens) parts.push(I18n.t("sib.signal.tokens", { v: lat.output_tokens }));
      if (lat.model) parts.push(I18n.t("sib.signal.model", { v: lat.model }));
      el.setAttribute("data-tooltip", I18n.t("sib.signal.tooltip", { metrics: parts.join(" · ") }));

      wrap.style.display = "";
      if (sep) sep.style.display = "";

      // Mobile: bind tap-to-show popup once (flag prevents re-binding on every update)
      if (!el._signalTapBound) {
        el._signalTapBound = true;
        el.addEventListener("click", (e) => {
          if (window.innerWidth > 768) return;  // desktop: native title tooltip is fine
          e.stopPropagation();
          // Remove any existing popup
          const existing = document.querySelector(".sib-signal-popup");
          if (existing) { existing.remove(); return; }

          const popup = document.createElement("div");
          popup.className = "sib-signal-popup";
          // Format tooltip text: replace " · " with newlines for readability
          popup.textContent = el.title.replace(/ · /g, "\n");
          document.body.appendChild(popup);

          // Position: above the signal element, aligned to its left edge
          const rect = el.getBoundingClientRect();
          let   left = rect.left;
          // Prevent overflow off right edge
          const popupWidth = 220;
          if (left + popupWidth > window.innerWidth - 8) {
            left = window.innerWidth - popupWidth - 8;
          }
          popup.style.left = left + "px";
          popup.style.visibility = "hidden";
          // Use rAF to get actual rendered height before positioning
          requestAnimationFrame(() => {
            const popupHeight = popup.getBoundingClientRect().height;
            popup.style.top  = (rect.top - popupHeight - 6) + "px";
            popup.style.visibility = "";
          });

          // Close on next tap anywhere
          setTimeout(() => {
            document.addEventListener("click", () => popup.remove(), { once: true });
          }, 0);
        });
      }
    },

    // ── Message helpers ────────────────────────────────────────────────────

    // Live tool group state. For the outer stream this is a single pointer
    // pair; for a phase body (concurrent fan-out) the pointers live on the
    // body element itself, so N parallel subagents never share one group.
    _liveToolGroup:     null,  // outer stream's open .tool-group DOM element
    _liveLastToolItem:  null,  // outer stream's last .tool-item (for tool_result pairing)

    // Resolve the tool-group pointers for a render container. The outer
    // #messages node keeps its pointers on Sessions; any other container
    // (a phase body) keeps its own on the element, isolating concurrent runs.
    _toolGroupCtx(container) {
      const outer = RenderTarget.outer();
      if (!container || container === outer) {
        return {
          get group() { return Sessions._liveToolGroup; },
          set group(v) { Sessions._liveToolGroup = v; },
          get item() { return Sessions._liveLastToolItem; },
          set item(v) { Sessions._liveLastToolItem = v; },
        };
      }
      return {
        get group() { return container._liveToolGroup || null; },
        set group(v) { container._liveToolGroup = v; },
        get item() { return container._liveLastToolItem || null; },
        set item(v) { container._liveLastToolItem = v; },
      };
    },

    // Append a diff block to the message stream (for edit/write previews).
    appendDiff(rows, truncated, hiddenLines) {
      // Deprecated no-op; diff is now rendered inline within the tool-item.
    },

    // Append a tool_call as a compact item inside the live tool group.
    // Creates the group if it doesn't exist yet.
    appendToolCall(name, args, summary) {
      const messages = RenderTarget.current();
      const ctx = Sessions._toolGroupCtx(messages);
      if (!ctx.group || !ctx.group.isConnected) {
        ctx.group = _makeToolGroup();
        ctx.item = null;
        messages.appendChild(ctx.group);
      }
      ctx.item = _addToolCallToGroup(ctx.group, name, args, summary);
      _scrollToBottomIfNeeded(messages);
    },

    // Update the last tool-item with a result status tick.
    // If the tool group was collapsed by an intervening info message (e.g.
    // "Subagent start/completed" during invoke_skill), fall back to the last
    // still-running .tool-item in the DOM.
    appendToolResult(result, ui = null) {
      const messages = RenderTarget.current();
      const ctx = Sessions._toolGroupCtx(messages);
      const promoted = _isPromotedToolResult(ui);
      if (ctx.group && ctx.item && ctx.group.isConnected && ctx.item.isConnected) {
        _completeLastToolItem(ctx.group, result, { ui });
        if (promoted) {
          _collapseToolGroup(ctx.group);
          ctx.group = null;
          ctx.item = null;
          _promoteToolResult(messages, ui);
          _scrollToBottomIfNeeded(messages);
        }
        return;
      }
      if (messages) {
        const running = messages.querySelectorAll(".tool-item-status.running");
        if (running.length > 0) {
          const item = running[running.length - 1].closest(".tool-item");
          if (item) {
            _completeToolItem(item, result, { ui });
            if (promoted) {
              _promoteToolResult(messages, ui);
              _scrollToBottomIfNeeded(messages);
            }
            return;
          }
        }
      }
    },

    // Append stdout lines to the currently running tool-item.
    // Shows the stdout area automatically on first content.
    appendToolStdout(lines) {
      // Resolve the target tool-item.
      // After a session switch, the live pointer is null because the messages
      // pane was wiped and re-rendered from history. In that case fall back to
      // the last .tool-item visible in the DOM — the in-flight tool the stdout
      // belongs to.
      const messages = RenderTarget.current();
      let toolItem = Sessions._toolGroupCtx(messages).item;
      if (!toolItem || !toolItem.isConnected) {
        if (messages) {
          const items = messages.querySelectorAll(".tool-item");
          if (items.length > 0) toolItem = items[items.length - 1];
        }
      }

      // If no tool-item exists yet, history is still loading via HTTP.
      // Buffer the lines and they will be flushed once _fetchHistory appends its fragment.
      if (!toolItem) {
        if (!_pendingStdoutLines) _pendingStdoutLines = [];
        _pendingStdoutLines.push(...lines);
        return;
      }

      _applyStdoutToItem(toolItem, lines);
    },

    // Append a token usage line. By default it attaches to the most recent
    // .tool-item (so it visually belongs to that tool); falls back to the
    // outer message list when no tool-item is available (e.g. plain
    // assistant turn with no tool calls).
    appendTokenUsage(ev, container, hostItem) {
      const messages = container || RenderTarget.current();
      const host = hostItem || Sessions._toolGroupCtx(messages).item || null;
      const el = document.createElement("div");
      el.className = "token-usage-line";

      // Delta: +N or -N with colour coding
      const delta    = ev.delta_tokens || 0;
      const deltaStr = delta >= 0 ? `+${delta.toLocaleString()}` : `${delta.toLocaleString()}`;
      let   deltaCls = delta > 10000 ? "tu-delta-high" : delta > 5000 ? "tu-delta-mid" : "tu-delta-ok";
      if (delta < 0) deltaCls = "tu-delta-neg";

      // Cache indicator [*] when cache was used
      const cacheRead  = ev.cache_read  || 0;
      const cacheWrite = ev.cache_write || 0;
      const cacheUsed  = cacheRead > 0 || cacheWrite > 0;

      // Input: base tokens + cache breakdown
      const promptTokens = ev.prompt_tokens || 0;
      let inputStr = promptTokens.toLocaleString();
      if (cacheUsed) {
        const parts = [];
        if (cacheRead  > 0) parts.push(`${cacheRead.toLocaleString()} read`);
        if (cacheWrite > 0) parts.push(`${cacheWrite.toLocaleString()} write`);
        inputStr += ` (cache: ${parts.join(", ")})`;
      }

      // Cost: 5 decimal places (matches CLI precision)
      // :api       => "$0.00123"   (exact, from API response)
      // :price     => "~$0.00123"  (estimated from pricing table)
      // :estimated => "N/A"        (model unknown in pricing table)
      const rawCost = ev.cost || 0;
      const symbol = typeof Billing !== "undefined" ? Billing.getCurrencySymbol() : "$";
      const cost = typeof Billing !== "undefined" ? Billing.convertCost(rawCost) : rawCost;
      let costStr;
      if (!ev.cost_source || ev.cost_source === "estimated") {
        costStr = "N/A";
      } else if (ev.cost_source === "price") {
        costStr = `~${symbol}${cost.toFixed(5)}`;
      } else {
        costStr = `${symbol}${cost.toFixed(5)}`;
      }

      // Always-visible: label, delta, cache indicator, cost
      // Detail fields (Input/Output/Total) are hidden until hover
      el.innerHTML =
        `<span class="tu-label">[Tokens]</span>` +
        `<span class="tu-sep">|</span>` +
        `<span class="tu-delta ${deltaCls}">${escapeHtml(deltaStr)}</span>` +
        (cacheUsed ? `<span class="tu-sep">|</span><span class="tu-cache">[*]</span>` : "") +
        `<span class="tu-sep">|</span>` +
        `<span class="tu-cost">Cost: ${escapeHtml(costStr)}</span>` +
        `<span class="tu-detail">` +
          `<span class="tu-sep">|</span>` +
          `<span class="tu-field">Input: <b>${escapeHtml(inputStr)}</b></span>` +
          `<span class="tu-sep">|</span>` +
          `<span class="tu-field">Output: <b>${(ev.completion_tokens || 0).toLocaleString()}</b></span>` +
          `<span class="tu-sep">|</span>` +
          `<span class="tu-field">Total: <b>${(ev.total_tokens || 0).toLocaleString()}</b></span>` +
        `</span>`;

      el.classList.add(host ? "tu-attached" : "tu-standalone");
      if (host) {
        host.appendChild(el);
      } else {
        const last = messages.lastElementChild;
        const wrap = last && last.classList && last.classList.contains("msg-assistant-wrap") ? last : null;
        (wrap || messages).appendChild(el);
        if (!container) _scrollToBottomIfNeeded(messages);
      }
    },

    // Collapse the live tool group for the current render container (call when
    // AI starts responding or task ends). Inside a pinned phase body this
    // collapses that body's group; otherwise the outer stream's.
    collapseToolGroup() {
      const ctx = Sessions._toolGroupCtx(RenderTarget.current());
      if (ctx.group) {
        _collapseToolGroup(ctx.group);
        ctx.group = null;
        ctx.item = null;
      }
    },

    buildUserBubbleHtml(ev) {
      return _buildUserBubbleHtml(ev);
    },

    // Queue optimistic WebUI bubbles by DOM node so in-flight sends stamp or
    // retract the exact bubble instead of guessing from timestamps or position.
    noteOptimisticUserBubble(bubble) {
      if (!_activeId || !bubble) return;
      (_pendingWebBubbles[_activeId] || (_pendingWebBubbles[_activeId] = [])).push(bubble.parentNode);
    },

    consumeOptimisticUserBubble(createdAt) {
      const wrap = _takePendingBubble();
      if (!wrap) return false;
      if (createdAt) {
        const el = wrap.querySelector(".msg-user");
        if (el) el.dataset.createdAt = createdAt;
        Sessions.markRendered(_activeId, createdAt);
      }
      return true;
    },

    // Render a user bubble that has no optimistic counterpart (steering input,
    // IM channels, cron, API) and register its timestamp so a history replay
    // skips it instead of drawing a duplicate.
    appendLiveUserBubble(ev) {
      const el = Sessions.appendMsg("user", Sessions.buildUserBubbleHtml(ev), { time: ev.created_at || new Date() });
      if (el && ev.created_at) el.dataset.createdAt = ev.created_at;
      Sessions.markRendered(ev.session_id, ev.created_at);
      return el;
    },

    // Retract the optimistic bubble of a message that was enqueued instead.
    removeEarliestPendingUserBubble() {
      const wrap = _takePendingBubble();
      if (wrap) wrap.remove();
    },

    archiveErrors() {
      RenderTarget.outer()?.querySelectorAll(".msg-error:not(.msg-history-error)").forEach(el => {
        el.classList.add("msg-history-error");
        el.querySelectorAll(".msg-error-actions, .retry-btn, .error-action-btn").forEach(action => action.remove());
        const credit = el.querySelector(".error-credit-message");
        if (credit) credit.textContent = I18n.t("error.insufficient_credit.history");
      });
    },

    // Previews are transient plain text; only the final message enters history.
    _assistantStreams: new Map(),

    appendAssistantDelta(ev) {
      const key = `${ev.session_id}:${ev.message_id}`;
      let stream = Sessions._assistantStreams.get(key);
      if (!stream || !stream.el.isConnected) {
        const el = document.createElement("div");
        el.className = "msg msg-assistant msg-streaming";
        RenderTarget.current().appendChild(el);
        // Keep the existing progress indicator below the streaming output.
        const progress = Sessions._sessionProgress[ev.session_id]?.el;
        if (progress?.parentNode) progress.parentNode.appendChild(progress);
        stream = { el, seq: 0, content: "", timer: null, renderedAt: 0 };
        Sessions._assistantStreams.set(key, stream);
      }
      if (ev.seq <= stream.seq) return;
      stream.seq = ev.seq;
      stream.content += ev.delta;

      if (stream.timer !== null) return;
      // The server already batches deltas at ~20fps, so paint right away —
      // except for very long replies, where marked + hljs need more headroom.
      const interval = stream.content.length > 8000 ? 100 : 0;
      const wait = Math.max(0, interval - (Date.now() - stream.renderedAt));
      stream.timer = setTimeout(() => _paintAssistantStream(stream), wait);
    },

    clearAssistantStreams(ev = null) {
      for (const [key, stream] of Sessions._assistantStreams) {
        if (ev && key !== `${ev.session_id}:${ev.message_id}`) continue;
        clearTimeout(stream.timer);
        stream.el.remove();
        Sessions._assistantStreams.delete(key);
      }
    },

    appendMsg(type, html, { time } = {}) {
      if (type === "user") Sessions.archiveErrors();
      // Starting a new assistant/user/info message: close any open tool group
      if (type !== "tool") Sessions.collapseToolGroup();

      const messages = RenderTarget.current();

      // For error messages: remove any existing error messages first to avoid duplicates
      if (type === "error") {
        messages.querySelectorAll(".msg-error:not(.msg-history-error)").forEach(el => el.remove());
      }

      const el = document.createElement("div");
      el.className = `msg msg-${type}`;
      let assistantWrap = null;
      // Assistant messages are rendered as Markdown (raw text → HTML via marked).
      // All other types receive pre-escaped HTML strings and are inserted directly.
      if (type === "assistant") {
        assistantWrap = document.createElement("div");
        assistantWrap.className = "msg-assistant-wrap";
        assistantWrap.appendChild(el);
        // Stash the raw markdown for the copy button. If the caller passed
        // pre-rendered HTML (e.g. feedback card), dataset.raw will still hold it;
        // the copy handler falls back to textContent in that case.
        if (time) el.dataset.createdAt = time;
        _fillMarkdownMessage(el, html, time, assistantWrap);
      } else {
        el.innerHTML = html;
      }

      if (type === "user") {
        const wrap = document.createElement("div");
        wrap.className = "msg-user-wrap";
        wrap.appendChild(el);
        const bar = _appendUserActionBar(el, wrap);
        if (time) _appendMsgTime(bar, time);
        messages.appendChild(wrap);
        _refreshEditButtons(messages);
        // Sending always jumps to the bottom, even when the user was browsing
        // history before hitting send.
        messages.scrollTop = messages.scrollHeight;
        _userScrolledUp = false;
        return el;
      } else {
        // For error messages, add a retry button
        if (type === "error") {
          const retryBtn = document.createElement("button");
          retryBtn.className = "retry-btn";
          retryBtn.textContent = I18n.t("chat.retry");
          retryBtn.onclick = () => {
            if (!_activeId) return;
            WS.send({
              type: "message",
              session_id: _activeId,
              content: I18n.t("chat.continue")
            });
            retryBtn.disabled = true;
          };
          const rawDetail = el.querySelector(".error-raw-detail");
          if (rawDetail) el.removeChild(rawDetail);
          const actions = document.createElement("div");
          actions.className = "msg-error-actions";
          el.querySelectorAll(".error-action-btn").forEach(a => actions.appendChild(a));
          actions.appendChild(retryBtn);
          el.appendChild(actions);
          if (rawDetail) el.appendChild(rawDetail);
        }
        messages.appendChild(assistantWrap || el);
      }
      _scrollToBottomIfNeeded(messages);
    },

    /** Render the end-of-turn "✓ Done" summary from a `complete` payload. */
    appendCompleteSummary(ev) {
      const costSource = ev.cost_source;
      const symbol = typeof Billing !== "undefined" ? Billing.getCurrencySymbol() : "$";
      const rawCost = ev.cost || 0;
      const cost = typeof Billing !== "undefined" ? Billing.convertCost(rawCost) : rawCost;
      const costDisplay = (!costSource || costSource === "estimated")
        ? "N/A"
        : `${symbol}${cost.toFixed(4)}`;
      let mainLine = I18n.t("chat.done", { n: ev.iterations, cost: costDisplay });
      if (typeof ev.duration === "number" && ev.duration > 0) {
        mainLine += I18n.t("chat.done.duration", { duration: Duration.format(ev.duration) });
      }
      let cacheLine = null;
      const cs = ev.cache_stats;
      const total = cs && (cs.total_requests || cs["total_requests"]);
      const hits = cs && (cs.cache_hit_requests || cs["cache_hit_requests"]);
      const cachedTokens = cs && (cs.cache_read_input_tokens || cs["cache_read_input_tokens"]);
      if (total && total > 0 && cachedTokens && cachedTokens > 0) {
        const rate = ((hits / total) * 100).toFixed(1);
        const tokensFmt = cachedTokens >= 1000
          ? `${(cachedTokens / 1000).toFixed(1)}k`
          : `${cachedTokens}`;
        cacheLine = I18n.t("chat.done.cache", {
          rate, hits, total: total, tokens: tokensFmt
        });
      }
      Sessions.appendInfo(`✓ ${mainLine}`, cacheLine);
    },

    appendInfo(text, subline) {
      Sessions.collapseToolGroup();
      const messages = RenderTarget.current();
      const el = document.createElement("div");
      el.className   = subline ? "msg msg-info msg-info-main" : "msg msg-info";
      el.textContent = text;
      messages.appendChild(el);
      if (subline) {
        const sub = document.createElement("div");
        sub.className = "msg msg-info-sub";
        sub.textContent = subline;
        messages.appendChild(sub);
      }
      _scrollToBottomIfNeeded(messages);
    },

    updateFeedbackCountdown(ev) {
      const previous = _feedbackCountdowns.get(ev.session_id);
      if (ev.resolved) {
        if (ev.request_id && previous?.request_id !== ev.request_id) return;
        _feedbackCountdowns.delete(ev.session_id);
        if (ev.session_id === Sessions.activeId && ev.resolution === "timeout") {
          document.querySelectorAll(".feedback-card:not(.feedback-card--submitted)").forEach(card => {
            card.classList.add("feedback-card--submitted");
            card.querySelector(".feedback-status").textContent = I18n.t("chat.feedback_timeout");
            card.querySelectorAll("button, input").forEach(el => { el.disabled = true; });
          });
        }
      } else {
        _feedbackCountdowns.set(ev.session_id, ev);
        if (ev.session_id === Sessions.activeId && Composer.text($("user-input")).trim()) {
          _interveneFeedbackCountdown();
        }
      }
      _refreshFeedbackStatus();
    },

    // Display an ask_user UI card with clickable options.
    showFeedbackRequest(question, context, options, questions) {
      Sessions.collapseToolGroup();
      const messages = RenderTarget.current();
      const list = _normalizeFeedbackQuestions(questions, question, options);

      if (list.length === 0) return;

      const card = _buildFeedbackCard(list, context, false);
      messages.appendChild(card);
      _refreshFeedbackStatus();
      _scrollToBottomIfNeeded(messages);
    },

    // ── Per-session progress state ──────────────────────────────────────
    //
    // Each session maintains its own progress state so switching sessions
    // and switching back does NOT reset the elapsed timer.
    //
    // State map: { [sessionId]: { el, interval, startTime, type, displayText } }
    //   el          — DOM element (.progress-msg) currently in #messages (or null if detached)
    //   interval    — setInterval id for the ticking counter (or null if detached)
    //   startTime   — Date.now()-compatible ms timestamp when progress began
    //   type        — "thinking" | "retrying" | "idle_compress" | …
    //   displayText — the label shown before the "(Ns)" suffix

    _sessionProgress: {},
    _sessionTodos: {},
    _todoClearTimer: null,

    _getProgressState(id) {
      if (!id) return null;
      if (!Sessions._sessionProgress[id]) {
        Sessions._sessionProgress[id] = { el: null, interval: null, startTime: null, type: null, displayText: null, metadata: null, lastChunkAt: null };
      }
      return Sessions._sessionProgress[id];
    },

    // Compact a token count: 1234 → "1.2k", 12345 → "12k", 1234567 → "1.2M".
    _compactTokenCount(n) {
      if (n < 1000) return String(n);
      if (n < 1_000_000) {
        const k = n / 1000;
        return k >= 10 ? `${Math.floor(k)}k` : `${k.toFixed(1)}k`;
      }
      const m = n / 1_000_000;
      return m >= 10 ? `${Math.floor(m)}M` : `${m.toFixed(1)}M`;
    },

    // Render LLM streaming output token count as "↓ 234 tokens".
    // Returns null when no positive output_tokens — matches CLI behaviour
    // (input is hidden mid-stream because most providers only ship
    // input_tokens with the final usage frame).
    _formatTokenSuffix(metadata) {
      if (!metadata) return null;
      const output = metadata.output_tokens;
      if (output == null || output <= 0) return null;
      return `↓ ${Sessions._compactTokenCount(output)} tokens`;
    },

    // Compose the live progress line:
    //   "<text>… (Ns · ↓N tokens · reasoning…)"
    // The "reasoning" tail surfaces inter-chunk silence so users see
    // the model is in extended thinking, not stuck. Threshold mirrors
    // ProgressHandle::IDLE_HINT_THRESHOLD_SECONDS. Animated dots avoid
    // duplicating the elapsed counter.
    _composeProgressLine(displayText, startTime, metadata, lastChunkAt) {
      const now = Date.now();
      const elapsed = startTime ? Math.floor((now - startTime) / 1000) : 0;
      const tokenStr = Sessions._formatTokenSuffix(metadata);
      const parts = [];
      if (elapsed > 0) parts.push(Duration.format(elapsed, { decimals: 0 }));
      if (tokenStr) parts.push(tokenStr);
      if (tokenStr && lastChunkAt) {
        const idle = Math.floor((now - lastChunkAt) / 1000);
        if (idle >= 2) {
          const frames = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];
          const frame = frames[Math.floor(now / 250) % frames.length];
          parts.push(`reasoning ${frame} `);
        }
      }
      if (parts.length === 0) return displayText;
      // Server-provided labels often end in their own ellipsis ("正在执行命令...");
      // appending another one renders "…… (3s)".
      const label = displayText.replace(/(?:\.{2,}|…)\s*$/, "");
      return `${label}… (${parts.join(" · ")})`;
    },

    // Build the display label for a given progress type (pure — no side effects).
    _buildDisplayText(text, progress_type, metadata) {
      if (progress_type === "thinking") {
        return text || getRandomThinkingVerb();
      } else if (progress_type === "retrying") {
        const { attempt, total } = metadata || {};
        if (text && attempt && total) {
          return `${I18n.t("chat.retrying")}: ${text} (${attempt}/${total})`;
        } else if (attempt && total) {
          return `${I18n.t("chat.retrying")} (${attempt}/${total})`;
        }
        return text || I18n.t("chat.retrying");
      } else if (progress_type === "idle_compress") {
        return text || "Compressing...";
      } else if (progress_type === "vision") {
        return I18n.t("chat.vision");
      } else if (progress_type === "video_vision") {
        return I18n.t("chat.videoVision");
      } else if (progress_type === "audio_stt") {
        return I18n.t("chat.audioStt");
      }
      return text || I18n.t("chat.thinking");
    },

    // Attach the progress UI (DOM element + setInterval) for a given session.
    // Requires the session's progress state to already have startTime + displayText set.
    _attachProgressUI(id) {
      const state = Sessions._getProgressState(id);
      if (!state || !state.startTime) return;

      // Only attach if this session is currently visible
      if (id !== _activeId) return;

      const messages = RenderTarget.outer();
      if (!messages) return;

      // Clean up any previous DOM/timer for this session (idempotent)
      Sessions._detachProgressUI(id);

      const el = document.createElement("div");
      el.className = "progress-msg";
      el.textContent = Sessions._composeProgressLine(state.displayText, state.startTime, state.metadata, state.lastChunkAt);
      messages.appendChild(el);
      state.el = el;
      _scrollToBottomIfNeeded(messages);

      // Tick at 250ms so streaming token counts feel live.  The elapsed
      // counter only displays whole seconds, but token numbers update at
      // sub-second cadence on fast streams.
      state.interval = setInterval(() => {
        if (state.el) {
          state.el.textContent = Sessions._composeProgressLine(state.displayText, state.startTime, state.metadata, state.lastChunkAt);
        }
      }, 250);
    },

    // Detach only the DOM element and timer for a session, preserving logical state
    // (startTime, type, displayText).  Called when switching away from a session.
    _detachProgressUI(id) {
      const state = Sessions._sessionProgress[id];
      if (!state) return;
      if (state.interval) {
        clearInterval(state.interval);
        state.interval = null;
      }
      if (state.el) {
        state.el.remove();
        state.el = null;
      }
    },

    showProgress(text, progress_type = "thinking", metadata = {}, startedAt = null) {
      const sid = _activeId;
      if (!sid) return;

      const newStartTime = startedAt || Date.now();

      const existing = Sessions._sessionProgress[sid];
      if (existing && existing.el) {
        // Same start time → same progress phase. Most common case during LLM
        // streaming (token counts arriving every ~250ms with message: null).
        // Keep the existing displayText so the random "thinking" verb does
        // NOT churn on every chunk. Just refresh metadata; the interval tick
        // will repaint with fresh tokens.
        if (existing.startTime === newStartTime) {
          existing.type     = progress_type;
          existing.metadata = metadata || {};
          existing.lastChunkAt = Date.now();
          // Only adopt a new displayText if the server actually sent one.
          if (text) existing.displayText = Sessions._buildDisplayText(text, progress_type, metadata);
          return;
        }
        // Different start time → new progress phase. Update state in-place
        // and reset the timer base, but reuse the existing DOM element so
        // the user never sees the indicator disappear/reappear.
        const newDisplayText = Sessions._buildDisplayText(text, progress_type, metadata);
        existing.type        = progress_type;
        existing.startTime   = newStartTime;
        existing.displayText = newDisplayText;
        existing.metadata    = metadata || {};
        existing.lastChunkAt = newStartTime;
        existing.el.textContent = Sessions._composeProgressLine(newDisplayText, newStartTime, metadata, existing.lastChunkAt);
        if (existing.interval) clearInterval(existing.interval);
        existing.interval = setInterval(() => {
          if (existing.el) {
            existing.el.textContent = Sessions._composeProgressLine(existing.displayText, existing.startTime, existing.metadata, existing.lastChunkAt);
          }
        }, 250);
        _scrollToBottomIfNeeded(RenderTarget.outer());
        return;
      }

      // No existing visible progress — create from scratch.
      Sessions.clearProgress(sid);

      const state = Sessions._getProgressState(sid);
      state.type        = progress_type;
      state.startTime   = newStartTime;
      state.displayText = Sessions._buildDisplayText(text, progress_type, metadata);
      state.metadata    = metadata || {};
      state.lastChunkAt = newStartTime;

      Sessions._attachProgressUI(sid);
    },

    clearProgress(sessionIdOrMessage = null, finalMessage = null) {
      // Backward-compatible overload resolution:
      //   clearProgress()                       — clear active session
      //   clearProgress("some message")          — clear active session + final message
      //   clearProgress(sessionId)               — clear specific session (id looks like UUID)
      //   clearProgress(sessionId, "message")    — clear specific session + final message
      let sid;
      if (sessionIdOrMessage && typeof sessionIdOrMessage === "string") {
        // Heuristic: session IDs are UUIDs (contain hyphens or are 32+ hex chars).
        // Anything else is treated as a finalMessage for the active session.
        if (/^[0-9a-f-]{8,}$/i.test(sessionIdOrMessage)) {
          sid = sessionIdOrMessage;
        } else {
          finalMessage = sessionIdOrMessage;
          sid = _activeId;
        }
      } else {
        sid = _activeId;
      }
      if (!sid) return;

      const state = Sessions._sessionProgress[sid];
      if (!state) return;

      // Detach DOM + timer
      Sessions._detachProgressUI(sid);

      // Show final message if provided (for idle_compress, etc.)
      if (finalMessage && state.type && state.type !== "thinking") {
        Sessions.appendInfo(`· ${finalMessage}`);
      }

      // Clear logical state
      state.startTime   = null;
      state.type        = null;
      state.displayText = null;
      state.metadata    = null;
      state.lastChunkAt = null;
    },

    // ── Todo list ─────────────────────────────────────────────────────
    // Force-fetch the authoritative todos snapshot from the server for a
    // session. WS todo_update broadcasts are fire-and-forget — if the
    // "all completed" empty-array broadcast (sent when the last task
    // completes) is lost, the panel gets stuck on a stale state with no way
    // to recover. Calling this on session switch and WS reconnect lets the
    // panel always self-heal by reading the ground-truth snapshot (which
    // reads live agent.todos server-side).
    _refreshTodos(id) {
      if (!id) return;
      fetch(`/api/sessions/${encodeURIComponent(id)}`)
        .then(r => r.ok ? r.json() : null)
        .then(data => {
          const s = data && data.session;
          if (!s || _activeId !== id) return;
          Sessions._sessionTodos[id] = Array.isArray(s.todos) ? s.todos : [];
          if (_activeId === id) Sessions._renderTodoPanel();
        }).catch(() => {});
    },

    // updateTodos(todos) — called from ws-dispatcher on "todo_update".
    // Stores the latest todo snapshot per session and re-renders the compact
    // session-bar entry for the active session. Mirrors the CLI TodoArea
    // behaviour while keeping the conversation height unchanged.
    updateTodos(todos) {
      const sid = _activeId;
      if (!sid) return;
      const next = Array.isArray(todos) ? todos : [];
      const prev = Sessions._sessionTodos[sid] || [];

      // UX: when the backend clears todos (all_completed auto-clear), keep
      // showing the just-finished list briefly so the user can actually see
      // the "all done" state instead of the panel vanishing instantly.
      // If new todos arrive during the grace period, cancel the pending hide.
      if (next.length === 0 && prev.length > 0) {
        // Backend just cleared todos = all_completed. The last broadcast
        // we received was the *previous* state (last task still pending),
        // so paint a final "all done" snapshot before the delayed hide.
        const allDone = prev.map(t => ({ ...t, status: "completed" }));
        Sessions._sessionTodos[sid] = allDone;
        if (Sessions._todoClearTimer) {
          clearTimeout(Sessions._todoClearTimer);
        }
        Sessions._todoClearTimer = setTimeout(() => {
          Sessions._todoClearTimer = null;
          Sessions._sessionTodos[sid] = [];
          if (_activeId === sid) Sessions._renderTodoPanel();
        }, 2500);
        Sessions._renderTodoPanel();
        return;
      }

      // Cancel any pending hide — new work arrived or session switched.
      if (Sessions._todoClearTimer) {
        clearTimeout(Sessions._todoClearTimer);
        Sessions._todoClearTimer = null;
      }

      Sessions._sessionTodos[sid] = next;
      Sessions._renderTodoPanel();
    },

    // Render the stable session-bar todo entry. The icon always remains in
    // place; progress details expand only while the active session has todos.
    _renderTodoPanel() {
      const panel = document.getElementById("todo-panel");
      const trigger = document.getElementById("todo-trigger");
      const close = document.getElementById("todo-close");
      const countEl = document.getElementById("todo-count");
      const summaryEl = document.getElementById("todo-summary");
      const listEl = document.getElementById("todo-list");
      if (!panel || !trigger || !close || !countEl || !summaryEl || !listEl) return;

      const sid = _activeId;
      const todos = (sid && Sessions._sessionTodos[sid]) || [];
      const hasTodos = !!sid && todos.length > 0;
      const completed = todos.filter(t => t && t.status === "completed").length;
      const total = todos.length;

      panel.classList.toggle("has-todos", hasTodos);
      trigger.disabled = !hasTodos;
      close.setAttribute("aria-label", I18n.t("chat.todo.close"));

      if (!hasTodos) {
        countEl.textContent = "";
        summaryEl.textContent = "";
        listEl.textContent = "";
        trigger.style.width = "";
        const emptyLabel = I18n.t("chat.todo.empty");
        trigger.setAttribute("data-tooltip", emptyLabel);
        trigger.setAttribute("aria-label", emptyLabel);
        Sessions._setTodoPopoverOpen(false);
        return;
      }

      const count = `${completed}/${total}`;
      const progress = I18n.t("chat.todo.progress", { completed, total });
      countEl.textContent = count;
      summaryEl.textContent = progress;
      trigger.setAttribute("data-tooltip", `${I18n.t("chat.todo.open")} · ${progress}`);
      trigger.setAttribute("aria-label", trigger.getAttribute("data-tooltip"));
      // Keep the empty slot genuinely compact, then animate to the exact
      // width needed by the current count instead of reserving a wide box.
      trigger.style.width = `${Math.min(84, 40 + count.length * 7)}px`;

      listEl.innerHTML = todos.map(t => {
        const done = t && t.status === "completed";
        const cls = done ? "todo-item done" : "todo-item";
        const text = escapeHtml(String((t && t.task) || ""));
        const icon = done
          ? `<svg class="todo-icon" viewBox="0 0 16 16" fill="none"><circle cx="8" cy="8" r="6.5" fill="currentColor" stroke="currentColor" stroke-width="1"/><path d="M5 8.2l2 2 4-4.4" stroke="var(--color-text-inverse, #fff)" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>`
          : `<svg class="todo-icon" viewBox="0 0 16 16" fill="none"><circle cx="8" cy="8" r="6.5" stroke="currentColor" stroke-width="1.5"/></svg>`;
        return `<div class="${cls}">${icon}<span class="todo-text"><span class="todo-text__content">${text}</span></span></div>`;
      }).join("");
      listEl.querySelectorAll(".todo-item").forEach(item => {
        _setupHorizontalTextOverflow(item, {
          viewportSelector: ".todo-text",
          contentSelector: ".todo-text__content",
          activeClass: "todo-text-scrolling",
          fadeClass: "todo-text-leading-fade",
          distanceProperty: "--todo-text-scroll-distance",
          durationProperty: "--todo-text-scroll-duration",
          revealPadding: 12,
          measureDelay: 120,
        });
      });
      if (trigger.getAttribute("aria-expanded") === "true") {
        Sessions._positionTodoPopover();
      }
    },

    _positionTodoPopover() {
      const trigger = document.getElementById("todo-trigger");
      const popover = document.getElementById("todo-popover");
      if (!trigger || !popover || popover.hidden) return;

      const triggerRect = trigger.getBoundingClientRect();
      const popoverRect = popover.getBoundingClientRect();
      const margin = 12;
      const idealLeft = triggerRect.left + triggerRect.width / 2;
      const minLeft = margin + popoverRect.width / 2;
      const maxLeft = window.innerWidth - margin - popoverRect.width / 2;
      popover.style.left = `${Math.max(minLeft, Math.min(idealLeft, maxLeft))}px`;
      popover.style.top = `${triggerRect.top - 6}px`;
    },

    _setTodoPopoverOpen(open) {
      const panel = document.getElementById("todo-panel");
      const trigger = document.getElementById("todo-trigger");
      const popover = document.getElementById("todo-popover");
      if (!panel || !trigger || !popover) return;

      const shouldOpen = !!open && panel.classList.contains("has-todos");
      popover.hidden = !shouldOpen;
      panel.classList.toggle("is-open", shouldOpen);
      trigger.setAttribute("aria-expanded", String(shouldOpen));
      if (shouldOpen) Sessions._positionTodoPopover();
    },

    _initTodoPanel() {
      const panel = document.getElementById("todo-panel");
      const trigger = document.getElementById("todo-trigger");
      const close = document.getElementById("todo-close");
      const bar = document.getElementById("session-info-bar");
      if (!panel || !trigger || !close) return;

      trigger.addEventListener("click", () => {
        if (trigger.disabled) return;
        Sessions._setTodoPopoverOpen(trigger.getAttribute("aria-expanded") !== "true");
      });
      close.addEventListener("click", () => {
        Sessions._setTodoPopoverOpen(false);
        trigger.focus();
      });
      document.addEventListener("click", e => {
        if (!panel.contains(e.target)) Sessions._setTodoPopoverOpen(false);
      });
      document.addEventListener("keydown", e => {
        if (e.key !== "Escape" || trigger.getAttribute("aria-expanded") !== "true") return;
        Sessions._setTodoPopoverOpen(false);
        trigger.focus();
      });
      window.addEventListener("resize", () => Sessions._positionTodoPopover());
      if (bar) bar.addEventListener("scroll", () => Sessions._positionTodoPopover(), { passive: true });

      Sessions._renderTodoPanel();
    },

    // Delete all progress state for a session (used when session is removed).
    _deleteProgressState(id) {
      Sessions._detachProgressUI(id);
      delete Sessions._sessionProgress[id];
      delete Sessions._sessionTodos[id];
    },

    // Clear progress for ALL sessions (used on WS disconnect).
    clearAllProgress() {
      for (const id of Object.keys(Sessions._sessionProgress)) {
        Sessions._detachProgressUI(id);
      }
      // Wipe the entire map — all state is stale after disconnect
      Sessions._sessionProgress = {};
    },

    // ── Create ─────────────────────────────────────────────────────────────

    /** Create a new session and navigate to it. */
    async create(agentProfile = null) {
      const maxN = _sessions.reduce((max, s) => {
        const m = s.name.match(/^Session (\d+)$/);
        return m ? Math.max(max, parseInt(m[1], 10)) : max;
      }, 0);
      const name = "Session " + (maxN + 1);

      const res  = await fetch("/api/sessions", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        // No profile: the server applies the default agent from Settings.
        body:    JSON.stringify(agentProfile ? { name, agent_profile: agentProfile, source: "manual" } : { name, source: "manual" })
      });
      const data = await res.json();
      if (!res.ok) { alert(I18n.t("sessions.createError") + (data.error || "unknown")); return; }

      const session = data.session;
      if (!session) return;

      Sessions.add(session);

      Sessions.renderList();
      Sessions.select(session.id);
    },

    // ── History loading ────────────────────────────────────────────────────

    /** Load the most recent page of history for a session (called on first visit). */
    loadHistory(id) {
      window.ChatNavigator?.setSession(id);
      return _fetchHistory(id, null, false);
    },

    /** Load older history (called when user scrolls to top). */
    loadMoreHistory(id) {
      const state = _historyState[id];
      if (!state || !state.hasMore) return;
      return _fetchHistory(id, state.beforeCursor, true);
    },

    isHistoricalWindow() {
      const state = _historyState[_activeId];
      return !!(state?.hasAfter || state?.replacing);
    },

    loadNewerHistory() {
      const state = _historyState[_activeId];
      if (!state?.hasAfter || !state.afterCursor) return;
      return _fetchHistory(_activeId, null, false, { after: state.afterCursor });
    },

    jumpToHistory(roundId) {
      return _fetchHistory(_activeId, null, false, { around: roundId, replace: true });
    },

    async loadLatestHistory() {
      const id = _activeId;
      const loaded = await _fetchHistory(id, null, false, { replace: true });
      if (loaded && id === _activeId && Sessions.find(id)?.status === "running") {
        WS.send({ type: "subscribe", session_id: id });
      }
      return loaded;
    },

    deferLiveHistory(event) {
      if (!Sessions.isHistoricalWindow()) return false;
      if (["history_user_message", "assistant_message", "tool_call", "tool_result"].includes(event.type)) {
        const state = _historyState[_activeId];
        state.liveRevision = (state.liveRevision || 0) + 1;
      }
      _showNewMessageBanner();
      return true;
    },

    /** Check if there is more history to load for a session. */
    hasMoreHistory(id) {
      return _historyState[id]?.hasMore ?? true;
    },

    /** Register a live-WS-rendered round's created_at so history replay skips it. */
    markRendered(id, createdAt) {
      if (!createdAt) return;
      const dedup = _renderedCreatedAt[id] || (_renderedCreatedAt[id] = new Set());
      dedup.add(createdAt);
    },

    /** Mark a session as having a pending task that should start after subscribe. */
    setPendingRunTask(sessionId) {
      _pendingRunTaskId = sessionId;
    },

    /** Consume and return the pending run-task session id (clears it). */
    takePendingRunTask() {
      const id = _pendingRunTaskId;
      _pendingRunTaskId = null;
      return id;
    },

    /** Register a message (optionally with attachments) to send after subscribe is confirmed. */
    setPendingMessage(sessionId, content, display = null, files = null, references = null) {
      _pendingMessage = { session_id: sessionId, content, display, files, references };
    },

    /** Consume and return the pending message (clears it). */
    takePendingMessage() {
      const msg = _pendingMessage;
      _pendingMessage = null;
      return msg;
    },

    /** Hover-reveal for an overflowing single-line label, shared with the todo
     *  popover and the project headers (projects.js). */
    _setupHorizontalTextOverflow,
  };

  return Sessions;
})();

// ─────────────────────────────────────────────────────────────────────────
// Session Info Bar interactions (model switcher + working-directory switcher
// + session-actions dropdown). Two self-contained IIFEs that bind themselves
// on document (event delegation), so no explicit init() call is needed —
// they just work once this file is loaded.
//
// Moved here from app.js verbatim; kept as IIFEs to preserve private state
// (benchmark cache, open/closed flags) without polluting the Sessions closure.
// ─────────────────────────────────────────────────────────────────────────

// ── Session Info Bar Model Switcher ───────────────────────────────────────
(function() {
  let _isOpen = false;

  function _closeModelDropdown() {
    const dropdown = $("sib-model-dropdown");
    if (dropdown) dropdown.style.display = "none";
    _isOpen = false;
    const sibModel = $("sib-model");
    if (sibModel) sibModel.classList.remove("is-open");
    // Removing a hovered row does not fire mouseout, so the price tooltip would
    // otherwise stay pinned over the closed dropdown.
    Tooltip.hide();
    ModelPicker.closeSubmodelPanel();
  }

  // Toggle model dropdown when clicking on model name. The caret beside it is a
  // click target of its own: it opens the quick-switch panel — the same one the
  // dropdown row exposes — without going through the full catalog first.
  document.addEventListener("click", async (e) => {
    const modelEl = e.target.closest("#sib-model");
    const caretEl = e.target.closest("#sib-model .sib-caret");
    if (modelEl) {
      e.stopPropagation();

      if (_isOpen) {
        _closeModelDropdown();
        return;
      }

      // A running session cannot switch models (the server answers 409), but
      // reasoning effort still applies from the next call, so a busy pill opens
      // the reasoning card on its own.
      if (modelEl.classList.contains("sib-model-disabled")) {
        const reasoning = _reasoningOpts(modelEl.dataset.sessionId);
        if (!reasoning || reasoning.levels.length < 2) return;
        _openDropdownAt(modelEl, (dropdown) => {
          ModelPicker.populate(dropdown, { models: [], currentId: null, onSelect: () => {}, reasoning });
        });
        return;
      }

      if (caretEl) {
        const subInfo = _sibSubInfo(modelEl);
        // Models on custom endpoints expose no sibling variants; without this
        // guard the caret opens a panel holding nothing but its own header.
        if (subInfo.options.length > 1) {
          const opened = ModelPicker.toggleSubmodelPanel(modelEl, subInfo, (name, displayName) => {
            _switchSubModel(modelEl.dataset.sessionId, name, displayName);
          });
          if (opened) {
            _isOpen = true;
            modelEl.classList.add("is-open");
          }
          return;
        }
      }

      await _openDropdownAt(modelEl, () =>
        _populateModelDropdown(modelEl.dataset.sessionId, modelEl.dataset.modelId || null, _sibSubInfo(modelEl)));
      return;
    }

    // Close dropdown when clicking outside
    if (_isOpen && !e.target.closest(".sib-model-dropdown") && !e.target.closest(".sib-submodel-panel")) {
      _closeModelDropdown();
    }
  });

  // Fill the dropdown, then pin it above the pill (fixed positioning,
  // centered, 6px gap).
  async function _openDropdownAt(modelEl, fill) {
    const dropdown = $("sib-model-dropdown");
    if (!dropdown) return;
    await fill(dropdown);
    const rect = modelEl.getBoundingClientRect();
    dropdown.style.left = `${rect.left + rect.width / 2}px`;
    dropdown.style.top = `${rect.top - 6}px`;
    dropdown.style.transform = "translate(-50%, -100%)";
    dropdown.style.display = "block";
    _isOpen = true;
    modelEl.classList.add("is-open");
  }

  function _sibSubInfo(modelEl) {
    let options = [];
    try { options = JSON.parse(modelEl.dataset.subModelOptions || "[]"); } catch (_) {}
    return {
      options: Array.isArray(options) ? options : [],
      current: modelEl.dataset.subModel || null,
      cardModel: modelEl.dataset.cardModel || null
    };
  }

  // The reasoning card follows the model the session actually runs on (a
  // sub-model can belong to a different family than its card), so its stops
  // come from the session payload mirrored on the pill, not the catalog row.
  function _reasoningOpts(sessionId) {
    const pill = $("sib-model");
    if (!pill) return null;
    let levels = [];
    try { levels = JSON.parse(pill.dataset.reasoningLevels || "[]"); } catch (_) {}
    return {
      levels,
      offMode: pill.dataset.reasoningOff || "omit",
      current: pill.dataset.reasoningEffort || "off",
      onChange: (level) => _switchReasoning(sessionId, level),
    };
  }

  // Resolves to the level the server stored (it may snap to a reachable stop),
  // or false so the card can roll back. The pill is redrawn by the session
  // broadcast, so nothing else is patched here.
  async function _switchReasoning(sessionId, level) {
    try {
      const res = await fetch(`/api/sessions/${sessionId}/reasoning_effort`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ reasoning_effort: level })
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || "Unknown error");
      return data.reasoning_effort || level;
    } catch (e) {
      console.error("Failed to switch reasoning effort:", e);
      return false;
    }
  }

  // Populate dropdown with available models
  async function _populateModelDropdown(sessionId, currentModelId, subInfo) {
    subInfo = subInfo || { options: [], current: null, cardModel: null };
    const dropdown = $("sib-model-dropdown");
    if (!dropdown) return;

    try {
      const res = await fetch(`/api/config?session_id=${encodeURIComponent(sessionId)}`);
      const data = await res.json();
      const models = data.models || [];
      const mediaCaps = data.media_capabilities || {};

      if (models.length === 0) {
        dropdown.innerHTML = '<div style="padding:0.75rem;text-align:center;color:var(--color-text-secondary);font-size:0.6875rem;">No models configured</div>';
        return;
      }

      ModelPicker.populate(dropdown, {
        models,
        currentId: currentModelId,
        mediaCaps,
        subInfo,
        onSelect: (m) => _switchModel(sessionId, m.id, m.model),
        onSwitchSubModel: (name, displayName) => _switchSubModel(sessionId, name, displayName),
        onSwitchRowSubModel: (m, name, displayName) => _switchModelAndSubModel(sessionId, m, name, displayName),
        onConfigureMedia: _goConfigureMedia,
        reasoning: _reasoningOpts(sessionId),
      });
    } catch (e) {
      console.error("Failed to load models:", e);
      dropdown.innerHTML = '<div style="padding:0.75rem;text-align:center;color:var(--color-error);font-size:0.6875rem;">Error loading models</div>';
    }
  }

  // Switch the session's current card. modelId is the stable runtime id,
  // modelName is for optimistic display.
  async function _switchModel(sessionId, modelId, modelName) {
    _closeModelDropdown();

    try {
      const res = await fetch(`/api/sessions/${sessionId}/model`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ model_id: modelId })
      });

      const data = await res.json();

      if (!res.ok) {
        throw new Error(data.error || "Unknown error");
      }

      // The status bar is updated by the session_update broadcast that the
      // backend emits inside this same request. Don't touch sibModel here:
      // the broadcast typically arrives BEFORE this fetch resolves (WS frame
      // vs HTTP response on separate TCP streams), so writing here would
      // overwrite the already-correct value with an incomplete one.

      console.log(`Switched session ${sessionId} to model ${modelName} (${modelId})`);
    } catch (e) {
      console.error("Failed to switch model:", e);
      alert("Failed to switch model: " + e.message);
    }
  }

  // Pin (or clear) the session's sub-model. Pass modelName=null to clear.
  // displayName is what we optimistically show in the status bar.
  async function _switchSubModel(sessionId, modelName, displayName) {
    _closeModelDropdown();

    try {
      const res = await fetch(`/api/sessions/${sessionId}/submodel`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ model_name: modelName })
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || "Unknown error");

      // The status bar is updated by the session_update broadcast that the
      // backend emits inside this same request. Don't touch sibModel here.
    } catch (e) {
      console.error("Failed to switch sub-model:", e);
      alert("Failed to switch sub-model: " + e.message);
    }
  }

  // A variant picked on a row that is not the session's current model: the
  // sub-model is pinned under the card, and the backend validates the name
  // against the card's provider, so the session has to run on that model first.
  async function _switchModelAndSubModel(sessionId, m, modelName, displayName) {
    _closeModelDropdown();

    try {
      const res = await fetch(`/api/sessions/${sessionId}/model`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ model_id: m.id })
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error || "Unknown error");
    } catch (e) {
      console.error("Failed to switch model and sub-model:", e);
      alert("Failed to switch model: " + e.message);
      return;
    }

    await _switchSubModel(sessionId, modelName, displayName);
  }

  // Navigate to media config.
  function _goConfigureMedia() {
    _closeModelDropdown();
    if (typeof Router !== "undefined") {
      Router.navigate("settings", { tab: "models", section: "media-section" });
    }
  }
})();

// ── Session Info Bar Working Directory Switcher ───────────────────────────
(function() {
  // Directory picker with predefined list
  // ── Tree-based directory picker ─────────────────────────────────────────
  const ICON_FOLDER_SVG = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/></svg>';
  const ICON_CARET_SVG  = '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><polyline points="9 18 15 12 9 6"/></svg>';
  const ICON_DRIVE_SVG  = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><line x1="22" y1="12" x2="2" y2="12"/><path d="M5.45 5.11L2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/><line x1="6" y1="16" x2="6.01" y2="16"/><line x1="10" y1="16" x2="10.01" y2="16"/></svg>';
  const ICON_STAR_SVG   = '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2.6L14.84 8.35L21.18 9.27L16.59 13.74L17.67 20.05L12 17.07L6.33 20.05L7.41 13.74L2.82 9.27L9.16 8.35L12 2.6Z"/></svg>';
  const DIR_FAVORITES_STORAGE_KEY = "clacky-directory-favorites";

  function normalizeFavoritePath(path) {
    return (path || "").trim().replaceAll("\\", "/").replace(/\/+$/, "") || "/";
  }

  function loadDirectoryFavorites() {
    try {
      const paths = JSON.parse(localStorage.getItem(DIR_FAVORITES_STORAGE_KEY) || "[]");
      if (!Array.isArray(paths)) return [];
      return [...new Set(paths.filter(path => typeof path === "string" && path.trim()).map(normalizeFavoritePath))];
    } catch (_e) {
      return [];
    }
  }

  function saveDirectoryFavorites(paths) {
    try {
      localStorage.setItem(DIR_FAVORITES_STORAGE_KEY, JSON.stringify(paths));
    } catch (_e) {}
  }

  function showDirectoryPicker(currentDir, sessionId) {
    return new Promise((resolve) => {
      const t = (key, fallback) => {
        const s = I18n.t(key);
        return (s && s !== key) ? s : fallback;
      };

      // Absolute browsing belongs to the session-independent directory API:
      // it remains usable even when a session's bound working directory was
      // deleted. Relative browsing can still use the session-scoped files API.
      const sessionLess = !sessionId;
      const mobileLayout = window.matchMedia("(max-width: 768px)");

      let currentPath = currentDir;
      let selectedPath = null;
      let currentPathExists = false;
      let currentHasChildDirs = false;
      let rootDir = ""; // absolute path of the session's working directory
      let homeDir = ""; // user home, used as a quick preset
      let defaultDir = ""; // default workspace from agent_config (or fallback)
      let showHidden = false;
      let placesLoaded = false;
      let currentPathLoaded = false;
      let sidebarPlaces = [];
      let directoryFavorites = loadDirectoryFavorites();

      // Fetch directory entries from API, returns dirs with absolute paths
      async function fetchDirs(relPath, absolute = false) {
        if (sessionLess || absolute) {
          // /api/dirs already returns absolute paths and operates in absolute mode.
          let url = `/api/dirs${relPath ? `?path=${encodeURIComponent(relPath)}` : ""}`;
          if (showHidden) url += `${url.includes("?") ? "&" : "?"}show_hidden=true`;
          const resp = await fetch(url);
          if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
          const data = await resp.json();
          rootDir = data.root || rootDir;
          homeDir = data.home || homeDir;
          defaultDir = data.default || defaultDir;
          if (!placesLoaded && data.places) {
            placesLoaded = true;
            sidebarPlaces = data.places;
            renderSidebar();
          }
          const dirs = (data.entries || []).filter(e => e.type === "dir");
          dirs.forEach(d => { d.absPath = d.path; d.absolute = true; });
          return { dirs, resolvedPath: data.path || data.root || relPath, exact: data.exact };
        }
        let url = `/api/sessions/${encodeURIComponent(sessionId)}/files?path=${encodeURIComponent(relPath || "")}`;
        if (absolute) url += "&absolute=true";
        if (showHidden) url += "&show_hidden=true";
        const resp = await fetch(url);
        if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
        const data = await resp.json();
        // Only update rootDir in relative mode; absolute mode would overwrite it with "/"
        if (!absolute) rootDir = data.root || rootDir;
        homeDir = data.home || homeDir;
        defaultDir = data.default || defaultDir;
        if (!placesLoaded && data.places) {
          placesLoaded = true;
          sidebarPlaces = data.places;
          renderSidebar();
        }
        const dirs = (data.entries || []).filter(e => e.type === "dir");
        // Convert relative paths to absolute
        dirs.forEach(d => {
          // Strip leading slashes from path to avoid double slashes
          const cleanPath = d.path.replace(/^\/+/, "");
          d.absPath = absolute ? ("/" + cleanPath) : (rootDir.replace(/\/+$/, "") + "/" + cleanPath);
          d.absolute = absolute; // Store absolute flag for child expansion
        });
        return { dirs, resolvedPath: data.path || data.root || relPath, exact: true };
      }

      // Build a flat list row for a directory entry (Finder-style)
      function buildDirNode(entry, _depth) {
        const node = document.createElement("div");
        node.className = "dp-node";

        const row = document.createElement("div");
        row.className = "dp-row";

        const icon = document.createElement("span");
        icon.className = "dp-icon";
        icon.innerHTML = ICON_FOLDER_SVG;

        const name = document.createElement("span");
        name.className = "dp-name";
        name.textContent = entry.name;

        row.appendChild(icon);
        row.appendChild(name);
        node.appendChild(row);

        // Mobile uses the conventional file-picker behavior: tap to enter.
        // Desktop keeps single-click selection and double-click navigation.
        let clickTimer = null;
        row.addEventListener("click", (e) => {
          e.stopPropagation();
          if (clickTimer) { clearTimeout(clickTimer); clickTimer = null; }
          if (mobileLayout.matches) {
            navigateTo(entry.absPath, true);
            return;
          }
          clickTimer = setTimeout(() => {
            clickTimer = null;
            listContainer.querySelectorAll(".dp-row.selected").forEach(el => el.classList.remove("selected"));
            row.classList.add("selected");
            setSelectedPath(entry.absPath);
          }, 200);
        });

        // Double-click: enter directory (navigate into it)
        row.addEventListener("dblclick", (e) => {
          e.stopPropagation();
          if (mobileLayout.matches) return;
          if (clickTimer) { clearTimeout(clickTimer); clickTimer = null; }
          navigateTo(entry.absPath, true);
        });

        node._dpEntry = entry;
        node._dpName  = name;
        node._dpRow   = row;
        return node;
      }

      // Create modal overlay
      const overlay = document.createElement("div");
      overlay.className = "modal-overlay dp-overlay";

      const cancelPicker = () => {
        overlay.remove();
        resolve(null);
      };

      // Create modal content — Finder-style layout
      const modal = document.createElement("div");
      modal.className = "modal-content dp-modal";

      // Mobile-only header — the desktop picker keeps its Finder-style layout.
      const mobileHeader = document.createElement("div");
      mobileHeader.className = "dp-mobile-header";

      const mobileTitle = document.createElement("span");
      mobileTitle.className = "dp-mobile-title";
      mobileTitle.textContent = t("sessions.modal.dirpicker.title", "Select Working Directory");

      const mobileCloseButton = document.createElement("button");
      mobileCloseButton.type = "button";
      mobileCloseButton.className = "dp-nav-btn dp-mobile-close";
      mobileCloseButton.title = t("sib.dir.cancel", "Cancel");
      mobileCloseButton.setAttribute("aria-label", mobileCloseButton.title);
      mobileCloseButton.innerHTML = '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M6 6l12 12M18 6L6 18"/></svg>';
      mobileCloseButton.addEventListener("click", cancelPicker);

      mobileHeader.appendChild(mobileTitle);
      mobileHeader.appendChild(mobileCloseButton);

      // Left sidebar — quick-access places (favorites + locations)
      const sidebar = document.createElement("div");
      sidebar.className = "dp-sidebar";
      sidebar.innerHTML = `<div class="dp-sidebar-label">${t("sib.dir.favorites", "快捷访问")}</div>`;

      // Main column — toolbar + list + footer
      const main = document.createElement("div");
      main.className = "dp-main";

      // ── Toolbar ──────────────────────────────────────────────────────
      const toolbar = document.createElement("div");
      toolbar.className = "dp-toolbar";

      // Back / Forward / Refresh buttons
      const backBtn = document.createElement("button");
      backBtn.className = "dp-nav-btn";
      backBtn.title = t("sib.dir.back", "后退");
      backBtn.innerHTML = `<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M22 12H2"/><path d="m9 4-7 8 7 8"/></svg>`;
      backBtn.disabled = true;

      const fwdBtn = document.createElement("button");
      fwdBtn.className = "dp-nav-btn";
      fwdBtn.title = t("sib.dir.forward", "前进");
      fwdBtn.innerHTML = `<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M2 12h20"/><path d="m15 4 7 8-7 8"/></svg>`;
      fwdBtn.disabled = true;

      const refreshBtn = document.createElement("button");
      refreshBtn.className = "dp-nav-btn";
      refreshBtn.title = t("sib.dir.refresh", "刷新");
      refreshBtn.innerHTML = `<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 24 24" fill="currentColor"><path transform="translate(3.5 3.5) scale(0.0166015625)" d="M914.17946 324.34283C854.308387 324.325508 750.895846 324.317788 750.895846 324.317788 732.045471 324.317788 716.764213 339.599801 716.764213 358.451121 716.764213 377.30244 732.045471 392.584453 750.895846 392.584453L955.787864 392.584453C993.448095 392.584453 1024 362.040424 1024 324.368908L1024 119.466667C1024 100.615347 1008.718742 85.333333 989.868367 85.333333 971.017993 85.333333 955.736735 100.615347 955.736735 119.466667L955.736735 256.497996C933.314348 217.628194 905.827487 181.795372 873.995034 149.961328 778.623011 54.584531 649.577119 0 511.974435 0 229.218763 0 0 229.230209 0 512 0 794.769791 229.218763 1024 511.974435 1024 794.730125 1024 1023.948888 794.769791 1023.948888 512 1023.948888 493.148681 1008.66763 477.866667 989.817256 477.866667 970.966881 477.866667 955.685623 493.148681 955.685623 512 955.685623 757.067153 757.029358 955.733333 511.974435 955.733333 266.91953 955.733333 68.263265 757.067153 68.263265 512 68.263265 266.932847 266.91953 68.266667 511.974435 68.266667 631.286484 68.266667 743.028524 115.531923 825.725634 198.233152 862.329644 234.839003 892.298522 277.528256 914.17946 324.34283L914.17946 324.34283Z" stroke="currentColor" stroke-width="35" stroke-linejoin="round"/></svg>`;

      const navBtns = document.createElement("div");
      navBtns.className = "dp-nav-btns";
      navBtns.appendChild(backBtn);
      navBtns.appendChild(fwdBtn);
      navBtns.appendChild(refreshBtn);

      // Breadcrumb
      const breadcrumb = document.createElement("div");
      breadcrumb.className = "dp-breadcrumb";

      const favoriteBtn = document.createElement("button");
      favoriteBtn.className = "dp-nav-btn dp-favorite-btn";
      favoriteBtn.innerHTML = ICON_STAR_SVG;
      favoriteBtn.disabled = true;

      toolbar.appendChild(navBtns);
      toolbar.appendChild(breadcrumb);
      toolbar.appendChild(favoriteBtn);
      main.appendChild(toolbar);

      // ── Column header ─────────────────────────────────────────────────
      const colHeader = document.createElement("div");
      colHeader.className = "dp-col-header";
      const colName = document.createElement("span");
      colName.className = "dp-col-name";
      colName.textContent = t("sib.dir.colName", "名称");
      // Hidden files toggle (right side of header)
      const hiddenToggle = document.createElement("label");
      hiddenToggle.className = "dp-hidden-toggle";
      const hiddenCheckbox = document.createElement("input");
      hiddenCheckbox.type = "checkbox";
      hiddenCheckbox.checked = false;
      const hiddenLabelText = document.createElement("span");
      hiddenLabelText.textContent = t("sib.dir.showHidden", "显示隐藏文件");
      hiddenToggle.appendChild(hiddenCheckbox);
      hiddenToggle.appendChild(hiddenLabelText);
      colHeader.appendChild(colName);
      colHeader.appendChild(hiddenToggle);
      main.appendChild(colHeader);

      // ── List container ────────────────────────────────────────────────
      const listContainer = document.createElement("div");
      listContainer.className = "dp-list";
      listContainer.innerHTML = `<div class="dp-loading">${t("sib.dir.loading", "加载中...")}</div>`;
      main.appendChild(listContainer);

      // ── Footer ────────────────────────────────────────────────────────
      const footer = document.createElement("div");
      footer.className = "dp-footer";

      const newFolderBtn = document.createElement("button");
      newFolderBtn.className = "btn btn-secondary btn-sm dp-newfolder-btn";
      newFolderBtn.innerHTML = `<svg xmlns="http://www.w3.org/2000/svg" width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><line x1="12" y1="5" x2="12" y2="19"/><line x1="5" y1="12" x2="19" y2="12"/></svg><span>${t("sib.dir.newFolder", "新建文件夹")}</span>`;
      newFolderBtn.disabled = true;

      const footerActions = document.createElement("div");
      footerActions.className = "dp-footer-actions";

      const cancelButton = document.createElement("button");
      cancelButton.className = "btn btn-secondary";
      cancelButton.textContent = t("sib.dir.cancel", "取消");
      cancelButton.onclick = cancelPicker;

      const confirmButton = document.createElement("button");
      confirmButton.className = "btn btn-primary";
      confirmButton.textContent = t("sib.dir.confirm", "确认");
      confirmButton.disabled = true;
      confirmButton.onclick = () => {
        if (!selectedPath) return;
        overlay.remove();
        resolve(selectedPath);
      };

      footerActions.appendChild(cancelButton);
      footerActions.appendChild(confirmButton);
      footer.appendChild(newFolderBtn);
      footer.appendChild(footerActions);
      main.appendChild(footer);

      modal.appendChild(mobileHeader);
      modal.appendChild(sidebar);
      modal.appendChild(main);

      overlay.appendChild(modal);
      document.body.appendChild(overlay);

      // ── History stack for back/fwd ────────────────────────────────────
      const history = [];
      let historyIndex = -1;
      let breadcrumbMenu = null;
      let breadcrumbMenuAnchor = null;
      let breadcrumbMenuRequest = 0;

      function setSelectedPath(path) {
        selectedPath = path || null;
        confirmButton.disabled = !selectedPath;
      }

      function refreshNavBtns() {
        backBtn.disabled = historyIndex <= 0;
        fwdBtn.disabled  = historyIndex >= history.length - 1;
      }

      // Render the sidebar quick-access favorites + drives
      function renderSidebar() {
        sidebar.innerHTML = "";

        const quickAccess = sidebarPlaces.filter(p => p.kind !== "drive");
        const drives = sidebarPlaces.filter(p => p.kind === "drive");

        const addSection = (labelKey, labelFallback, items) => {
          if (!items.length) return;
          const label = document.createElement("div");
          label.className = "dp-sidebar-label";
          label.textContent = t(labelKey, labelFallback);
          sidebar.appendChild(label);
          items.forEach(place => sidebar.appendChild(buildSidebarItem(place)));
        };

        addSection("sib.dir.favorites", "Quick access", quickAccess);
        // Favorites pointing at a quick-access place would render the same folder twice
        const placePaths = new Set(sidebarPlaces.map(place => comparablePath(place.path)));
        const userFavorites = directoryFavorites.filter(path => !placePaths.has(comparablePath(path)));
        if (userFavorites.length) {
          const label = document.createElement("div");
          label.className = "dp-sidebar-label";
          label.textContent = t("sib.dir.userFavorites", "My favorites");
          sidebar.appendChild(label);
          userFavorites.forEach(path => sidebar.appendChild(buildFavoriteSidebarItem(path)));
        }
        addSection("sib.dir.drives", "Drives", drives);
        refreshSidebarActive();
      }

      // Highlight the sidebar entry that matches the directory being browsed
      function refreshSidebarActive() {
        const active = currentPathLoaded ? comparablePath(currentPath) : "";
        sidebar.querySelectorAll("[data-path]").forEach(el => {
          const isActive = el.dataset.path === active;
          el.classList.toggle("active", isActive);
          if (isActive) el.setAttribute("aria-current", "true");
          else el.removeAttribute("aria-current");
        });
      }

      function buildSidebarItem(place) {
        const item = document.createElement("button");
        item.type = "button";
        item.className = "dp-sidebar-item";
        item.title = place.path;
        item.dataset.path = comparablePath(place.path);

        const icon = document.createElement("span");
        icon.className = "dp-sidebar-icon";
        icon.innerHTML = place.kind === "drive" ? ICON_DRIVE_SVG : ICON_FOLDER_SVG;

        const name = document.createElement("span");
        name.className = "dp-sidebar-name";

        let label = place.label;
        if (!label && place.kind === "drive" && place.letter) {
          label = I18n.t("sib.dir.places.drive", { letter: place.letter });
        }
        if (!label) label = t("sib.dir.places." + place.id, place.path);
        name.textContent = label;

        item.appendChild(icon);
        item.appendChild(name);
        item.addEventListener("click", () => navigateTo(place.path, true));
        return item;
      }

      function buildFavoriteSidebarItem(path) {
        const item = document.createElement("div");
        item.className = "dp-sidebar-favorite";
        item.title = path;

        const openButton = document.createElement("button");
        openButton.type = "button";
        openButton.className = "dp-sidebar-item dp-sidebar-favorite-open";
        openButton.dataset.path = comparablePath(path);

        const icon = document.createElement("span");
        icon.className = "dp-sidebar-icon";
        icon.innerHTML = ICON_FOLDER_SVG;

        const name = document.createElement("span");
        name.className = "dp-sidebar-name";
        name.textContent = path === "/" ? "/" : path.split("/").filter(Boolean).pop() || path;

        const removeButton = document.createElement("button");
        removeButton.type = "button";
        removeButton.className = "dp-sidebar-favorite-remove";
        removeButton.title = t("sib.dir.removeFavorite", "Remove from favorites");
        removeButton.setAttribute("aria-label", removeButton.title);
        removeButton.innerHTML = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M6 6l12 12M18 6L6 18"/></svg>';

        openButton.appendChild(icon);
        openButton.appendChild(name);
        openButton.addEventListener("click", () => navigateTo(path, true));
        removeButton.addEventListener("click", (e) => {
          e.stopPropagation();
          directoryFavorites = directoryFavorites.filter(favorite => favorite !== path);
          saveDirectoryFavorites(directoryFavorites);
          renderSidebar();
          refreshFavoriteButton();
        });

        item.appendChild(openButton);
        item.appendChild(removeButton);
        return item;
      }

      function refreshFavoriteButton() {
        const path = normalizeFavoritePath(currentPath);
        const isFavorite = directoryFavorites.includes(path);
        favoriteBtn.disabled = !currentPathLoaded || !currentPathExists;
        favoriteBtn.classList.toggle("active", isFavorite);
        favoriteBtn.setAttribute("aria-pressed", isFavorite ? "true" : "false");
        favoriteBtn.title = t(
          isFavorite ? "sib.dir.removeFavorite" : "sib.dir.addFavorite",
          isFavorite ? "Remove from favorites" : "Add to favorites"
        );
        favoriteBtn.setAttribute("aria-label", favoriteBtn.title);
      }

      function closeBreadcrumbMenu() {
        breadcrumbMenuRequest++;
        breadcrumbMenu?.remove();
        breadcrumbMenuAnchor?.classList.remove("open");
        breadcrumbMenu = null;
        breadcrumbMenuAnchor = null;
      }

      function positionBreadcrumbMenu(menu, anchor) {
        const rect = anchor.getBoundingClientRect();
        const maxLeft = Math.max(8, window.innerWidth - menu.offsetWidth - 8);
        menu.style.left = `${Math.min(rect.left, maxLeft)}px`;
        menu.style.top = `${rect.bottom + 4}px`;
      }

      async function toggleBreadcrumbMenu(anchor, parentPath) {
        if (breadcrumbMenuAnchor === anchor) {
          closeBreadcrumbMenu();
          return;
        }

        closeBreadcrumbMenu();
        const requestId = breadcrumbMenuRequest;
        const menu = document.createElement("div");
        menu.className = "dp-bc-menu";
        menu.innerHTML = `<div class="dp-bc-menu-state">${t("sib.dir.loading", "Loading…")}</div>`;
        overlay.appendChild(menu);
        breadcrumbMenu = menu;
        breadcrumbMenuAnchor = anchor;
        anchor.classList.add("open");
        positionBreadcrumbMenu(menu, anchor);

        try {
          const { dirs } = await fetchDirs(parentPath, true);
          if (requestId !== breadcrumbMenuRequest || breadcrumbMenu !== menu) return;
          menu.innerHTML = "";
          if (dirs.length === 0) {
            menu.innerHTML = `<div class="dp-bc-menu-state">${t("sib.dir.empty", "Empty directory")}</div>`;
          } else {
            dirs.forEach(entry => {
              const item = document.createElement("button");
              item.type = "button";
              item.className = "dp-bc-menu-item";
              item.innerHTML = `<span class="dp-bc-menu-icon">${ICON_FOLDER_SVG}</span>`;
              const label = document.createElement("span");
              label.className = "dp-bc-menu-name";
              label.textContent = entry.name;
              item.appendChild(label);
              item.addEventListener("click", (e) => {
                e.stopPropagation();
                closeBreadcrumbMenu();
                navigateTo(entry.absPath, true);
              });
              menu.appendChild(item);
            });
          }
          positionBreadcrumbMenu(menu, anchor);
        } catch (err) {
          if (requestId !== breadcrumbMenuRequest || breadcrumbMenu !== menu) return;
          console.error("dir picker breadcrumb load failed:", err);
          menu.innerHTML = `<div class="dp-bc-menu-state dp-bc-menu-error">${t("sib.dir.loadError", "Failed to load")}</div>`;
          positionBreadcrumbMenu(menu, anchor);
        }
      }

      function appendBreadcrumbPart(label, targetPath, current = false, showArrow = true) {
        const seg = document.createElement("button");
        seg.type = "button";
        seg.className = "dp-bc-seg";
        if (current) seg.classList.add("dp-bc-current");
        seg.textContent = label;
        seg.title = targetPath;
        seg.addEventListener("click", (e) => {
          e.stopPropagation();
          navigateTo(targetPath, true);
        });

        breadcrumb.appendChild(seg);
        if (showArrow) {
          const arrow = document.createElement("button");
          arrow.type = "button";
          arrow.className = "dp-bc-sep";
          arrow.title = targetPath;
          arrow.innerHTML = ICON_CARET_SVG;
          arrow.addEventListener("click", (e) => {
            e.stopPropagation();
            toggleBreadcrumbMenu(arrow, targetPath);
          });
          breadcrumb.appendChild(arrow);
        }
      }

      // Build a Windows-style breadcrumb from an absolute path.
      function refreshBreadcrumb(absPath) {
        closeBreadcrumbMenu();
        breadcrumb.classList.remove("editing");
        breadcrumb.innerHTML = "";
        if (!absPath) return;

        const normalized = absPath.replaceAll("\\", "/").replace(/\/+$/, "") || "/";
        const parts = normalized.split("/").filter(Boolean);
        let accumulated = "";

        if (normalized.startsWith("/")) {
          const isCurrent = parts.length === 0;
          appendBreadcrumbPart("/", "/", isCurrent, !isCurrent || currentHasChildDirs);
        } else if (parts.length > 0) {
          accumulated = parts.shift();
          const isCurrent = parts.length === 0;
          appendBreadcrumbPart(accumulated, `${accumulated}/`, isCurrent, !isCurrent || currentHasChildDirs);
        }

        parts.forEach((part, index) => {
          accumulated = normalized.startsWith("/")
            ? `${accumulated}/${part}`
            : `${accumulated}/${part}`;
          const targetPath = normalized.startsWith("/") ? accumulated || "/" : accumulated;
          const isCurrent = index === parts.length - 1;
          appendBreadcrumbPart(part, targetPath, isCurrent, !isCurrent || currentHasChildDirs);
        });

        requestAnimationFrame(() => { breadcrumb.scrollLeft = breadcrumb.scrollWidth; });
      }

      function enterAddressMode(value = currentPath) {
        closeBreadcrumbMenu();
        breadcrumb.classList.add("editing");
        breadcrumb.innerHTML = "";

        const input = document.createElement("input");
        input.type = "text";
        input.className = "dp-address-input";
        input.value = value || "";
        input.placeholder = t("sib.dir.inputPlaceholder", "Type or select a directory path");
        input.setAttribute("aria-label", input.placeholder);
        input.spellcheck = false;
        input.autocomplete = "off";
        input.setAttribute("autocapitalize", "off");
        breadcrumb.appendChild(input);

        let submitting = false;
        const cancel = () => {
          if (!breadcrumb.contains(input)) return;
          refreshBreadcrumb(currentPath);
          if (listContainer.querySelector(".dp-error")) navigateTo(currentPath, true, false);
        };
        IME.bindEnter(input, async () => {
          const path = input.value.trim();
          if (!path || submitting) return;
          submitting = true;
          input.disabled = true;
          const navigated = await navigateTo(path, true, true, true);
          if (navigated) {
            // Same-path navigation returns early without rebuilding the breadcrumb.
            if (breadcrumb.contains(input)) refreshBreadcrumb(currentPath);
            return;
          }
          enterAddressMode(path);
          const retryInput = breadcrumb.querySelector(".dp-address-input");
          retryInput?.classList.add("invalid");
        });
        input.addEventListener("keydown", (e) => {
          e.stopPropagation();
          if (e.key === "Escape") {
            e.preventDefault();
            cancel();
          }
        });
        input.addEventListener("click", (e) => e.stopPropagation());
        input.addEventListener("blur", () => {
          if (!submitting) cancel();
        });

        requestAnimationFrame(() => {
          input.focus();
          input.select();
        });
      }

      breadcrumb.addEventListener("click", (e) => {
        if (e.target === breadcrumb) enterAddressMode();
      });

      function comparablePath(path) {
        let normalized = (path || "").trim().replaceAll("\\", "/");
        if (normalized === "~" || normalized.startsWith("~/")) {
          normalized = `${homeDir}${normalized.slice(1)}`;
        }
        return normalized.replace(/\/+$/, "") || "/";
      }

      // Core navigation function
      async function navigateTo(dirPath, absolute = true, pushHistory = true, requireExact = false) {
        closeBreadcrumbMenu();
        if (pushHistory && historyIndex >= 0
          && comparablePath(currentPath) === comparablePath(dirPath)) {
          if (currentPathExists) setSelectedPath(currentPath);
          return true;
        }

        setSelectedPath(null);
        newFolderBtn.disabled = true;
        favoriteBtn.disabled = true;
        listContainer.innerHTML = `<div class="dp-loading">${t("sib.dir.loading", "加载中...")}</div>`;
        listContainer.querySelectorAll(".dp-row.selected").forEach(el => el.classList.remove("selected"));

        const useAbsolute = absolute || sessionLess || dirPath.startsWith("/");
        let relPath = dirPath;
        if (!sessionLess && !useAbsolute && rootDir && (dirPath === rootDir || dirPath.startsWith(rootDir + "/"))) {
          relPath = dirPath.substring(rootDir.length).replace(/^\/+/, "");
        }

        try {
          const { dirs, resolvedPath, exact } = await fetchDirs(relPath, useAbsolute);
          const exactMatch = exact === undefined
            ? comparablePath(resolvedPath) === comparablePath(dirPath)
            : exact;
          if (requireExact && !exactMatch) {
            throw new Error("Directory not found");
          }

          let effectivePath = useAbsolute && resolvedPath ? resolvedPath : dirPath;
          // After first relative load, rootDir is now known.
          if (rootDir && dirPath === "") {
            effectivePath = currentDir && (currentDir === rootDir || currentDir.startsWith(rootDir + "/"))
              ? currentDir
              : rootDir;
          }

          // A missing requested path may be resolved internally by /api/dirs so
          // it can still return quick-access places. Keep showing the path that
          // belongs to the session instead of silently replacing it with that
          // internal fallback directory.
          const displayPath = exactMatch ? effectivePath : dirPath;
          const isNewHistoryEntry = historyIndex < 0
            || comparablePath(history[historyIndex]) !== comparablePath(displayPath);
          if (pushHistory && isNewHistoryEntry) {
            history.splice(historyIndex + 1);
            history.push(displayPath);
            historyIndex = history.length - 1;
          }
          refreshNavBtns();

          currentPath = displayPath;
          currentPathExists = exactMatch;
          setSelectedPath(exactMatch ? effectivePath : null);
          currentHasChildDirs = exactMatch && dirs.length > 0;
          currentPathLoaded = true;
          newFolderBtn.disabled = !exactMatch;
          refreshBreadcrumb(displayPath);
          refreshFavoriteButton();
          refreshSidebarActive();
          listContainer.innerHTML = "";
          if (!exactMatch) {
            listContainer.innerHTML = `<div class="dp-empty dp-missing">${t("sib.dir.missing", "This folder no longer exists. Please select a new working directory.")}</div>`;
          } else if (dirs.length === 0) {
            listContainer.innerHTML = `<div class="dp-empty">${t("sib.dir.empty", "空目录")}</div>`;
          } else {
            const frag = document.createDocumentFragment();
            dirs.forEach(d => frag.appendChild(buildDirNode(d, 0)));
            listContainer.appendChild(frag);
          }
          return true;
        } catch (err) {
          console.error("dir picker load failed:", err);
          refreshFavoriteButton();
          listContainer.innerHTML = `<div class="dp-error">${t("sib.dir.loadError", "加载失败")}</div>`;
          return false;
        }
      }

      // Back / Forward
      backBtn.addEventListener("click", async () => {
        if (historyIndex <= 0) return;
        const targetIndex = historyIndex - 1;
        if (await navigateTo(history[targetIndex], true, false)) {
          historyIndex = targetIndex;
          refreshNavBtns();
        }
      });
      fwdBtn.addEventListener("click", async () => {
        if (historyIndex >= history.length - 1) return;
        const targetIndex = historyIndex + 1;
        if (await navigateTo(history[targetIndex], true, false)) {
          historyIndex = targetIndex;
          refreshNavBtns();
        }
      });
      refreshBtn.addEventListener("click", async () => {
        refreshBtn.disabled = true;
        try {
          await navigateTo(currentPath || currentDir, true, false);
        } finally {
          refreshBtn.disabled = false;
        }
      });
      favoriteBtn.addEventListener("click", () => {
        const path = normalizeFavoritePath(currentPath);
        if (directoryFavorites.includes(path)) {
          directoryFavorites = directoryFavorites.filter(favorite => favorite !== path);
        } else {
          directoryFavorites.push(path);
        }
        saveDirectoryFavorites(directoryFavorites);
        renderSidebar();
        refreshFavoriteButton();
      });

      // Hidden files toggle
      hiddenCheckbox.addEventListener("change", () => {
        showHidden = hiddenCheckbox.checked;
        navigateTo(currentPath || currentDir, true, false);
      });

      // New folder — inserts an editable placeholder row at the top of the list
      newFolderBtn.addEventListener("click", () => beginCreateFolder());

      function beginCreateFolder() {
        const parentDir = (currentPath || "").trim();
        if (!parentDir.startsWith("/")) {
          alert(t("sib.dir.mkdirError", "Failed to create folder: {{msg}}").replace("{{msg}}", "invalid parent path"));
          return;
        }

        const placeholder = document.createElement("div");
        placeholder.className = "dp-node dp-node-pending";

        const row = document.createElement("div");
        row.className = "dp-row dp-row-editing";

        const icon = document.createElement("span");
        icon.className = "dp-icon";
        icon.innerHTML = ICON_FOLDER_SVG;

        const nameSpan = document.createElement("span");
        nameSpan.className = "dp-name";

        row.appendChild(icon);
        row.appendChild(nameSpan);
        placeholder.appendChild(row);

        // Drop stubs and prepend
        const emptyEl = listContainer.querySelector(".dp-empty, .dp-loading, .dp-error");
        if (emptyEl) emptyEl.remove();
        listContainer.insertBefore(placeholder, listContainer.firstChild);

        startInlineEdit(nameSpan, t("sib.dir.newFolderDefault", "New Folder"), {
          onCommit: async (newName) => {
            const trimmed = (newName || "").trim();
            if (!trimmed) { placeholder.remove(); return; }
            try {
              const resp = await fetch("/api/dirs/mkdir", {
                method:  "POST",
                headers: { "Content-Type": "application/json" },
                body:    JSON.stringify({ parent: parentDir, name: trimmed })
              });
              const data = await resp.json().catch(() => ({}));
              if (!resp.ok || !data.ok) {
                alert(t("sib.dir.mkdirError", "Failed to create folder: {{msg}}")
                  .replace("{{msg}}", data.error || `HTTP ${resp.status}`));
                placeholder.remove();
                return;
              }
              const realEntry = {
                name:     data.name,
                path:     data.path,
                absPath:  data.path,
                absolute: true,
                type:     "dir"
              };
              const realNode = buildDirNode(realEntry, 0);
              placeholder.replaceWith(realNode);
              listContainer.querySelectorAll(".dp-row.selected").forEach(el => el.classList.remove("selected"));
              realNode._dpRow.classList.add("selected");
              setSelectedPath(data.path);
              currentHasChildDirs = true;
              refreshBreadcrumb(currentPath);
            } catch (err) {
              alert(t("sib.dir.mkdirError", "Failed to create folder: {{msg}}").replace("{{msg}}", err.message || String(err)));
              placeholder.remove();
            }
          },
          onCancel: () => placeholder.remove()
        });
      }

      // ── Inline rename editor (shared by mkdir) ────────────────────────
      function startInlineEdit(nameSpan, initialValue, { onCommit, onCancel }) {
        const input = document.createElement("input");
        input.type = "text";
        input.className = "dp-name-input";
        input.value = initialValue;
        input.spellcheck = false;
        input.autocomplete = "off";
        input.setAttribute("autocapitalize", "off");
        ["click", "dblclick", "mousedown"].forEach(ev =>
          input.addEventListener(ev, (e) => e.stopPropagation())
        );
        const parent = nameSpan.parentNode;
        parent.replaceChild(input, nameSpan);
        setTimeout(() => { input.focus(); input.select(); }, 0);
        let finished = false;
        const finish = (commit) => {
          if (finished) return;
          finished = true;
          const value = input.value;
          if (input.parentNode === parent) parent.replaceChild(nameSpan, input);
          if (commit) { try { onCommit && onCommit(value); } catch (e) { console.error(e); } }
          else        { try { onCancel && onCancel(); }      catch (e) { console.error(e); } }
        };
        IME.bindEnter(input, () => finish(true));
        input.addEventListener("keydown", (e) => {
          if (e.key === "Escape") { e.preventDefault(); finish(false); }
        });
        input.addEventListener("blur", () => finish(true));
      }

      // ── Initial load ───────────────────────────────────────────────────
      // Open the requested path directly. For a missing path, /api/dirs still
      // supplies quick-access places while navigateTo keeps the original path
      // visible and waits for the user to choose a replacement.
      navigateTo(currentDir || "/", true);

      overlay.addEventListener("keydown", (e) => {
        if (e.key !== "Escape") return;
        if (breadcrumbMenu) {
          e.preventDefault();
          closeBreadcrumbMenu();
          return;
        }
        cancelButton.click();
      });
      overlay.addEventListener("click", (e) => {
        if (breadcrumbMenu && !breadcrumbMenu.contains(e.target)) closeBreadcrumbMenu();
        if (e.target === overlay) cancelButton.click();
      });
      breadcrumb.addEventListener("scroll", closeBreadcrumbMenu);
    });
  }

  // Handle click on working directory
  document.addEventListener("click", async (e) => {
    const dirEl = e.target.closest("#sib-dir");
    if (dirEl) {
      e.stopPropagation();
      const sessionId = dirEl.dataset.sessionId;
      const currentDir = dirEl.dataset.workingDir || dirEl.textContent;

      dirEl.classList.add("is-open");
      const newDir = await showDirectoryPicker(currentDir, sessionId);
      dirEl.classList.remove("is-open");
      if (newDir && newDir !== currentDir) {
        _changeWorkingDirectory(sessionId, newDir);
      }
    }
    // Handle click on session ID — toggles a small actions dropdown with
    // items like "Download session files (for debugging)". Designed to be
    // extensible (more session-level actions can be added here later).
    const sibIdEl = e.target.closest("#sib-id");
    if (sibIdEl) {
      e.stopPropagation();
      const sessionId = sibIdEl.dataset.sessionId;
      if (!sessionId) return;
      _toggleSessionActionsDropdown(sibIdEl, sessionId);
      return;
    }

    // Handle click on an item inside the actions dropdown.
    const actionItem = e.target.closest(".sib-actions-item");
    if (actionItem) {
      e.stopPropagation();
      const action = actionItem.dataset.action;
      const sessionId = actionItem.dataset.sessionId;
      _closeSessionActionsDropdown();
      if (action === "download" && sessionId) {
        _downloadSessionBundle(sessionId, actionItem);
      }
      return;
    }

    // Click outside — close the actions dropdown if open.
    if (!e.target.closest("#sib-actions-dropdown")) {
      _closeSessionActionsDropdown();
    }
  });

  // Close dropdown on Escape.
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") _closeSessionActionsDropdown();
  });

  function _closeSessionActionsDropdown() {
    const dd = $("sib-actions-dropdown");
    if (dd && dd.style.display !== "none") dd.style.display = "none";
  }

  function _toggleSessionActionsDropdown(anchorEl, sessionId) {
    const dd = $("sib-actions-dropdown");
    if (!dd) return;

    // If already open for this session, close it (toggle behaviour).
    if (dd.style.display !== "none" && dd.dataset.sessionId === sessionId) {
      dd.style.display = "none";
      return;
    }

    _populateSessionActionsDropdown(dd, sessionId);
    dd.dataset.sessionId = sessionId;

    // Position the dropdown above the session ID element (same pattern as
    // the model switcher — fixed positioning, centered horizontally).
    const rect = anchorEl.getBoundingClientRect();
    dd.style.left = `${rect.left + rect.width / 2}px`;
    dd.style.top = `${rect.top - 6}px`;
    dd.style.transform = "translate(-50%, -100%)";
    dd.style.display = "block";
  }

  function _populateSessionActionsDropdown(dd, sessionId) {
    const t = (key, fallback) => {
      const s = I18n.t(key);
      return (s && s !== key) ? s : fallback;
    };
    dd.innerHTML = "";

    // Download item
    const item = document.createElement("div");
    item.className = "sib-actions-item";
    item.setAttribute("role", "menuitem");
    item.dataset.action = "download";
    item.dataset.sessionId = sessionId;

    const icon = document.createElement("span");
    icon.className = "sib-actions-icon";
    icon.innerHTML = `<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><polyline points="7 10 12 15 17 10"/><line x1="12" y1="15" x2="12" y2="3"/></svg>`;

    const label = document.createElement("span");
    label.className = "sib-actions-label";
    label.textContent = t("sessions.actions.download", "Download session files");

    const hint = document.createElement("span");
    hint.className = "sib-actions-hint";
    hint.textContent = t("sessions.actions.downloadHint", "for debugging");

    item.appendChild(icon);
    item.appendChild(label);
    item.appendChild(hint);
    dd.appendChild(item);
  }

  async function _downloadSessionBundle(sessionId, btnEl) {
    // btnEl may be a <button> (legacy) or a menu item <div> — guard accordingly.
    const wasDisabled = btnEl && btnEl.disabled;
    if (btnEl) {
      try { btnEl.disabled = true; } catch (_) {}
      btnEl.classList && btnEl.classList.add("is-loading");
    }
    try {
      const res = await fetch(`/api/sessions/${encodeURIComponent(sessionId)}/export`);
      if (!res.ok) {
        let msg = `HTTP ${res.status}`;
        try { const data = await res.json(); if (data.error) msg = data.error; } catch (_) {}
        alert(I18n.t("sessions.export.failed") + ": " + msg);
        return;
      }
      const blob = await res.blob();

      // Derive filename from Content-Disposition header, fall back to short id.
      let filename = `clacky-session-${sessionId.slice(0, 8)}.zip`;
      const cd = res.headers.get("Content-Disposition") || "";
      const m = cd.match(/filename="?([^"]+)"?/i);
      if (m) filename = m[1];

      const url = URL.createObjectURL(blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = filename;
      document.body.appendChild(a);
      a.click();
      a.remove();
      // Revoke on next tick so the browser has a chance to start the download.
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch (err) {
      console.error("Session export failed:", err);
      alert(I18n.t("sessions.export.failed") + ": " + err.message);
    } finally {
      if (btnEl) {
        try { btnEl.disabled = wasDisabled; } catch (_) {}
        btnEl.classList && btnEl.classList.remove("is-loading");
      }
    }
  }

  // Change working directory via backend API
  async function _changeWorkingDirectory(sessionId, newDir) {
    try {
      const res = await fetch(`/api/sessions/${sessionId}/working_dir`, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ working_dir: newDir })
      });
      
      const data = await res.json();
      
      if (!res.ok) {
        throw new Error(data.error || "Unknown error");
      }
      
      // Update UI optimistically (will be confirmed by session_update broadcast)
      const sibDir = $("sib-dir");
      const sibDirText = $("sib-dir-text");
      if (sibDir && sibDirText) {
        sibDirText.textContent = newDir;
        sibDir.dataset.workingDir = newDir;
      }
      
      console.log(`Changed session ${sessionId} directory to ${newDir}`);
    } catch (e) {
      console.error("Failed to change directory:", e);
      alert("Failed to change directory: " + e.message);
    }
  }

  // Expose the picker so other modules (e.g. the New Session modal binding in
  // the Sessions IIFE) can reuse it. Named distinctly to avoid colliding with
  // the native window.showDirectoryPicker File System Access API.
  window.openDirectoryPicker = showDirectoryPicker;

})();

document.addEventListener("langchange", () => {
  if (Sessions._lastSession) Sessions.updateInfoBar(Sessions._lastSession);
  Sessions._renderTodoPanel();
});

document.addEventListener("currencychange", () => {
  if (Sessions._lastSession) Sessions.updateInfoBar(Sessions._lastSession);
});

(function () {
  const sidebarList = document.getElementById("sidebar-list");
  if (!sidebarList) return;
  let scrollTimer = null;
  sidebarList.addEventListener("scroll", () => {
    sidebarList.classList.add("is-scrolling");
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(() => sidebarList.classList.remove("is-scrolling"), 1000);
  }, { passive: true });
})();

Clacky.Sessions = Sessions;
