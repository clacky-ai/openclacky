// ── app.js — Main entry point ──────────────────────────────────────────────
//
// Coordinates WS, Sessions, Tasks, Skills and Settings modules.
// Handles WS event dispatch and wires up all DOM event listeners.
//
// Load order (in index.html):
//   ws.js → sessions.js → tasks.js → skills.js → app.js
// ─────────────────────────────────────────────────────────────────────────

// ── DOM helper (shared by all modules loaded after this) ──────────────────
const $ = id => document.getElementById(id);

// ── Chat-only mode ────────────────────────────────────────────────────────
// Server-rendered flag (index.html): a trimmed deployment that shows nothing
// but one fresh chat session per page load. Never derivable from the URL.
const CHAT_ONLY = window.CLACKY_CHAT_ONLY === true;

// Hash routes that belong to the chat page itself. Anything else (settings,
// sessions, extensions, a session id) is the admin entry point.
function _isChatHash(hash) {
  const raw  = (hash || "").replace(/^#\/?/, "");
  const path = raw.split("?")[0];
  return path === "" || path === "new";
}

// ── Inject X-Lang header into every fetch request ─────────────────────────
const _nativeFetch = window.fetch;
window.fetch = function(input, init = {}) {
  const headers = new Headers(init.headers || {});
  if (!headers.has("X-Lang")) headers.set("X-Lang", I18n.lang());
  return _nativeFetch.call(this, input, { ...init, headers });
};

// ── Utilities (shared) ────────────────────────────────────────────────────
function escapeHtml(str) {
  return String(str)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

// ── Router ────────────────────────────────────────────────────────────────
//
// Single source of truth for panel visibility and URL hash.
//
// Views:
//   welcome            → /#new     (new-session landing page)
//   session/{id}       → /#session/{id}
//   tasks              → /#tasks
//   skills             → /#skills
//   settings           → /#settings
//
// Usage:
//   Router.navigate("session", { id: "abc123" })
//   Router.navigate("tasks")
//   Router.navigate("welcome")
//
// All panels must be listed in PANELS so they are hidden before the active
// one is shown. Modules must NOT touch panel display styles directly.
// ─────────────────────────────────────────────────────────────────────────
const PANELS = [
  "setup-panel",
  "onboard-panel",
  "welcome",
  "chat-panel",
  "task-detail-panel",
  "skills-panel",
  "channels-panel",
  "mcp-panel",
  "extensions-panel",
  "data-management-panel",
  "trash-panel",
  "archive-panel",
  "backup-panel",
  "profile-panel",
  "billing-panel",
  "settings-panel",
  "ext-slot-main-workspace",
];

const Router = (() => {
  let _current     = null;  // current view name
  let _params      = {};    // current params (e.g. { id: "abc" } for session view)
  // Teardown function returned by the current ext-workspace render (if any).
  // Invoked when leaving the workspace so the extension's WS subscriptions /
  // timers don't leak across re-entries. See the render contract in ext.js.
  let _wsTeardown  = null;
  let _skipNextHashChange = false;  // prevent echo loop when we set hash ourselves

  // ── Chat-view deep link notice (#session/<id>?prompt=…) ─────────────────
  // The welcome view renders its own notice; this is the same contract for a link
  // that targets an existing session. That composer lives in sessions.js, so the
  // clearing side is driven from a document-level listener instead.
  let _chatDeepLinkNotice = null;   // { kind: "normal" | "long" | "tooLong", count, max }

  function _renderChatDeepLinkNotice() {
    const el = $("chat-deeplink-notice");
    if (!el) return;
    if (!_chatDeepLinkNotice) {
      el.textContent = "";
      el.style.display = "none";
      return;
    }
    const n = _chatDeepLinkNotice;
    const key = n.kind === "tooLong" ? "newSession.deepLink.tooLong"
      : n.kind === "long" ? "newSession.deepLink.long"
      : "newSession.deepLink.fromLink";
    el.textContent = I18n.t(key, { count: n.count, max: n.max });
    el.style.display = "block";
  }

  function _applyChatDeepLinkNotice(deep) {
    if (deep && deep.tooLong) {
      _chatDeepLinkNotice = { kind: "tooLong", count: 0, max: deep.max };
    } else if (deep && deep.prompt) {
      _chatDeepLinkNotice = {
        kind:  deep.long ? "long" : "normal",
        count: deep.prompt.length,
        max:   deep.max,
      };
    } else {
      _chatDeepLinkNotice = null;
    }
    _renderChatDeepLinkNotice();
  }

  // The notice survives until the box is cleared — the rule the welcome view
  // follows too. Watching in the capture phase keeps sessions.js untouched.
  document.addEventListener("input", (event) => {
    if (!_chatDeepLinkNotice || _chatDeepLinkNotice.kind === "tooLong") return;
    const input = event.target;
    if (!input || input.id !== "user-input") return;
    if (!Composer.hasContent(input)) {
      _chatDeepLinkNotice = null;
      _renderChatDeepLinkNotice();
    }
  }, true);

  // Hide all panels. `keep` leaves one panel visible so switching between two
  // sessions never tears the chat pane down and repaints it from blank.
  function _hideAll({ keep = null } = {}) {
    PANELS.forEach(p => {
      if (p === keep) return;
      const el = $(p);
      if (el) el.style.display = "none";
    });
    _applyChatDeepLinkNotice(null);
  }

  // Update the URL hash without triggering a hashchange handler loop.
  // Only arm the skip-flag if the hash is actually going to change — otherwise
  // the browser fires no hashchange event and the flag would linger and
  // silently swallow the next real hashchange.
  function _setHash(hash) {
    if (CHAT_ONLY) return;
    const target = hash ? "#" + hash : "";
    if (location.hash === target || (target === "" && location.hash === "")) return;
    _skipNextHashChange = true;
    location.hash = hash;
  }

  // ── External deep links ─────────────────────────────────────────────────
  // "#new?prompt=<urlencoded>[&agent=<id>]" lets an outside page hand a task
  // over to a fresh session. The shape follows claude-cli:// and
  // claude://code/new: the text only lands in the composer for the user to
  // review and send, and the agent is preselected only when it exists.
  // The query lives in the hash, so it is never sent to the server — the
  // prompt cannot leak into a request log or any access record.
  const DEEP_LINK_MAX_PROMPT  = 5000;  // longer prompts are dropped, never truncated
  const DEEP_LINK_LONG_PROMPT = 1000;  // above this the notice carries a character count

  function _deepLinkParams(query) {
    const raw   = query.get("prompt") || query.get("q") || "";
    const agent = query.get("agent") || "";
    if (!raw && !agent) return null;
    const tooLong = raw.length > DEEP_LINK_MAX_PROMPT;
    return {
      prompt:  tooLong ? "" : raw,
      agent:   agent || null,
      tooLong,
      long:    !tooLong && raw.length > DEEP_LINK_LONG_PROMPT,
      max:     DEEP_LINK_MAX_PROMPT,
    };
  }

  // Resolve a hash string into { view, params }.
  function _parseHash(hash) {
    const h = (hash || "").replace(/^#\/?/, "");
    if (!h)                           return { view: "welcome",  params: {} };
    // Split the query off before matching paths: it must never end up inside a
    // path param ("#session/abc?prompt=x" used to resolve to the id "abc?prompt=x").
    const qAt  = h.indexOf("?");
    const path = qAt === -1 ? h : h.slice(0, qAt);
    const query = new URLSearchParams(qAt === -1 ? "" : h.slice(qAt + 1));
    if (path === "new") {
      const deepLink = _deepLinkParams(query);
      return { view: "welcome", params: deepLink ? { deepLink } : {} };
    }
    if (path === "tasks")             return { view: "tasks",    params: {} };
    if (path === "skills")            return { view: "skills",   params: {} };
    const mSkillDetail = path.match(/^skills\/(brand\/)?(.+)$/);
    if (mSkillDetail) {
      let detailName = mSkillDetail[2];
      try { detailName = decodeURIComponent(detailName); } catch (_) { /* keep raw */ }
      return { view: "skills", params: { detailName, brand: !!mSkillDetail[1] } };
    }
    if (path === "channels")          return { view: "channels", params: {} };
    if (path === "mcp")               return { view: "mcp",      params: {} };
    if (path === "extensions")        return { view: "extensions", params: {} };
    const mExtDetail = path.match(/^extensions\/(.+)$/);
    if (mExtDetail) {
      const source = query.get("source") || null;
      return { view: "extensions", params: { detailId: mExtDetail[1], source } };
    }
    if (path === "trash")             return { view: "trash",    params: {} };
    if (path === "archive")           return { view: "archive",  params: {} };
    if (path === "backup")            return { view: "backup",   params: {} };
    if (path === "profile")           return { view: "profile",  params: {} };
    // Legacy: #memories redirects to #profile (memories are now merged into
    // the profile panel). Kept so bookmarks / external links don't 404.
    if (path === "memories")          return { view: "profile",  params: {} };
    if (path === "billing")           return { view: "billing",  params: {} };
    if (path === "settings")          return { view: "settings", params: {} };
    const mExt = path.match(/^ext\/(.+)$/);
    if (mExt)                         return { view: "ext-workspace", params: { id: mExt[1] } };
    const m = path.match(/^session\/(.+)$/);
    if (m) {
      const deepLink = _deepLinkParams(query);
      return { view: "session", params: deepLink ? { id: m[1], deepLink } : { id: m[1] } };
    }
    return { view: "welcome", params: {} };
  }

  // Sidebar items managed by Router (keyed by view name → element id).
  // Router is the single authority for active highlight — modules must NOT
  // add/remove the "active" class on these elements themselves.
  // The three data-management views share one rail entry: they are tabs of a
  // single page, so any of them highlights the same sidebar item.
  const SIDEBAR_ITEMS = {
    tasks:    "tasks-sidebar-item",
    skills:   "skills-sidebar-item",
    channels: "channels-sidebar-item",
    mcp:      "mcp-sidebar-item",
    extensions: "extensions-sidebar-item",
    trash:    "data-management-sidebar-item",
    archive:  "data-management-sidebar-item",
    backup:   "data-management-sidebar-item",
    profile:  "profile-sidebar-item",
    billing:  "billing-sidebar-item",
  };

  // Tabs of the data-management page, in display order. The view name is also
  // the tab's hash route and its panel id prefix.
  const DATA_MANAGEMENT_TABS = ["archive", "trash", "backup"];

  // Show the data-management page with `tab` selected. Every tab keeps its own
  // panel element (module-owned body), only visibility is toggled here.
  function _showDataManagementTab(tab) {
    const page = $("data-management-panel");
    if (page) page.style.display = "flex";
    DATA_MANAGEMENT_TABS.forEach(name => {
      const panel = $(name + "-panel");
      if (panel) panel.style.display = name === tab ? "flex" : "none";
      const btn = $("tab-dm-" + name);
      if (btn) {
        btn.classList.toggle("active", name === tab);
        btn.setAttribute("aria-selected", String(name === tab));
      }
    });
  }

  // Remove active highlight from all Router-managed sidebar items.
  function _clearSidebarActive() {
    Object.values(SIDEBAR_ITEMS).forEach(id => {
      const el = $(id);
      if (el) el.classList.remove("active");
    });
    // Extension workspace nav items tag themselves with data-ext-workspace;
    // the Router owns their active highlight the same way as built-in items.
    document.querySelectorAll("[data-ext-workspace].active")
      .forEach(el => el.classList.remove("active"));
  }

  // Reveal #app on first navigation — ensures the correct view (and language)
  // is already in place before the user sees anything.
  // #app covers sidebar + main, so data-i18n elements in the sidebar are also
  // hidden until applyAll() has run (prevents flash of English sidebar labels).
  // The first session_list can beat DOMContentLoaded (extension scripts load
  // after app.js), so wait for it: modules restore their persisted layout
  // (aside collapsed / width, project list) in their DOMContentLoaded init.
  function _revealApp() {
    if (document.readyState === "loading") {
      document.addEventListener("DOMContentLoaded", _revealApp, { once: true });
      return;
    }
    const appEl = document.getElementById("app");
    if (!appEl || appEl.style.visibility !== "hidden") return;
    I18n.applyAll();  // Translate all data-i18n elements before revealing
    appEl.style.visibility = "";
    // Two frames so restored sidebar states are committed before transitions return
    requestAnimationFrame(() => requestAnimationFrame(() => {
      document.documentElement.classList.remove("booting");
    }));
  }

  // Core: apply a view change. Called both from navigate() and hashchange.
  // Async because the "session" case may need to fetch /api/sessions/:id when
  // the target session isn't in the paged sidebar list (search clicks, URL
  // deep links, share links, browser back/forward, notification jumps).
  async function _apply(view, params = {}) {
    const previousView = _current;
    _current = view;
    _params  = params;

    // Close sidebar on mobile when navigating to any view
    _mobileCloseSidebar();

    // ── Clean up previous state ──────────────────────────────────────────
    // Leaving the current view — if it was an ext-workspace, run its teardown
    // so the extension's WS subscriptions / timers don't leak across re-entries.
    if (typeof _wsTeardown === "function") {
      try { _wsTeardown(); } catch (_e) { /* extension teardown errors are non-fatal */ }
      _wsTeardown = null;
    }
    if (Sessions.activeId) {
      // Every branch below renders the sidebar once itself; rendering here too
      // rebuilt the whole list twice per navigation (a visible flicker).
      Sessions._cacheActiveAndDeselect({ render: false });
    }
    // A session→session switch keeps the chat shell on screen and only swaps
    // its contents, so the header/info bar must not blink out first.
    const stayingInChat = view === "session" && previousView === "session";
    if (!stayingInChat) {
      Sessions.updateInfoBar(null);  // hide info bar when leaving any session
      Sessions.updateChatHeader(null);  // and clear the header title
    }
    // Clear all sidebar highlights and settings button active state
    _clearSidebarActive();
    const btnSettings = $("btn-settings");
    if (btnSettings) btnSettings.classList.remove("active");

    _hideAll({ keep: stayingInChat ? "chat-panel" : null });

    // Leaving a session view → clear agent scope so agent panels don't linger
    // over non-session views. The session case re-sets it below.
    if (view !== "session" && window.Clacky && Clacky.ext && Clacky.ext.context.agentProfile) {
      Clacky.ext.setContext({ agentProfile: null, sessionId: null });
      if (Clacky.Aside) Clacky.Aside.onSession(null);
    }

    _revealApp();

    // ── Activate target panel + sidebar highlight ────────────────────────
    switch (view) {

      case "session": {
        const id = params.id;
        // findOrFetch falls back to the backend when the session isn't in the
        // sidebar's paged `_sessions` (search results, URL deep links, share
        // links, browser back/forward). On success it caches the row in the
        // local `_extraSessions` pool so subsequent sync `find` calls hit too.
        const s  = await Sessions.findOrFetch(id);
        if (!s) {
          // Truly not found (deleted, or never existed) — fall back to welcome.
          await _apply("welcome");
          return;
        }
        _setHash(`session/${id}`);
        $("chat-panel").style.display       = "flex";
        Sessions.updateChatHeader(s);
        Sessions.updateStatusBar(s.status);
        Sessions.updateInfoBar(s);
        Sessions._restoreMessagesPublic(id);
        // #session/<id>?prompt=… seeds the draft before the switch, so _setActiveId
        // restores it through the normal draft path: prefilled, never sent.
        if (params.deepLink && params.deepLink.prompt) {
          Sessions.setDraft(id, params.deepLink.prompt);
        }
        Sessions._setActiveId(id);
        _applyChatDeepLinkNotice(params.deepLink);
        // Scope agent UI / official panels to this session's agent profile, then
        // re-render every slot so the right panels appear (and a previous
        // agent's panels are cleared).
        if (window.Clacky && Clacky.ext) {
          Clacky.ext.setContext({ agentProfile: s.agent_profile || "general", sessionId: id });
          if (Clacky.Aside) Clacky.Aside.onSession(id);
          Clacky.ext.emit("session:agent-changed", { sessionId: id, agentProfile: s.agent_profile || "general" });
        }
        // Immediately re-attach saved progress UI (timer + spinner) so it appears
        // instantly without waiting for the async history fetch or WS replay.
        Sessions._attachProgressUI(id);
        WS.setSubscribedSession(id);
        // Only disable send button until server confirms subscription
        // Input field remains usable so user can type while waiting
        $("btn-send").disabled = true;
        WS.send({ type: "subscribe", session_id: id });
        Sessions.renderList({ scrollToActive: true });
        $("user-input").focus();

        // Load session-scoped skill list (filtered by agent profile) for slash autocomplete
        SkillAC.loadForSession(id);

        // Always reload history on every switch (cache is not used)
        Sessions.loadHistory(id);
        break;
      }

      case "tasks":
        _setHash("tasks");
        $("task-detail-panel").style.display = "flex";
        Tasks.onPanelShow();
        Sessions.renderList();
        break;

      case "skills":
        _setHash(params.detailName
          ? `skills/${params.brand ? "brand/" : ""}${encodeURIComponent(params.detailName)}`
          : "skills");
        $("skills-panel").style.display = "flex";
        Skills.onPanelShow({ detailName: params.detailName || null, brand: !!params.brand });
        Sessions.renderList();
        break;

      case "channels":
        _setHash("channels");
        $("channels-panel").style.display = "flex";
        Channels.onPanelShow();
        Sessions.renderList();
        break;

      case "mcp":
        _setHash("mcp");
        $("mcp-panel").style.display = "flex";
        Mcp.onPanelShow();
        Sessions.renderList();
        break;

      case "extensions":
        $("extensions-panel").style.display = "flex";
        if (params.detailId) {
          const sourceQs = params.source ? `?source=${encodeURIComponent(params.source)}` : "";
          _setHash(`extensions/${params.detailId}${sourceQs}`);
          Extensions.onPanelShow({ detailId: params.detailId, source: params.source });
        } else {
          _setHash("extensions");
          Extensions.onPanelShow();
        }
        Sessions.renderList();
        break;

      case "trash":
        _setHash("trash");
        _showDataManagementTab("trash");
        Trash.onPanelShow();
        Sessions.renderList();
        break;

      case "archive":
        _setHash("archive");
        _showDataManagementTab("archive");
        Archive.onPanelShow();
        Sessions.renderList();
        break;

      case "backup":
        _setHash("backup");
        _showDataManagementTab("backup");
        Backup.onPanelShow();
        Sessions.renderList();
        break;

      case "profile":
        _setHash("profile");
        $("profile-panel").style.display = "flex";
        Profile.onPanelShow();
        Sessions.renderList();
        break;

      case "billing":
        _setHash("billing");
        $("billing-panel").style.display = "flex";
        Billing.open();
        Sessions.renderList();
        break;

      case "settings":
        _setHash("settings");
        $("settings-panel").style.display = "";
        if (btnSettings) btnSettings.classList.add("active");
        Settings.open(params);
        Sessions.renderList();
        break;

      case "setup":
        // Full-screen mandatory setup (language + API key). No hash — keep URL clean.
        $("setup-panel").style.display = "flex";
        Sessions.renderList();
        break;

      case "onboard":
        // Kept for compatibility; setup-panel is now used for first-run setup.
        $("onboard-panel").style.display = "flex";
        Sessions.renderList();
        break;

      case "ext-workspace": {
        const ws = window.Clacky && Clacky.ext && Clacky.ext._getWorkspace(params.id);
        if (!ws) { await _apply("welcome"); return; }
        _setHash(`ext/${params.id}`);
        const container = $("ext-slot-main-workspace");
        container.replaceChildren();
        container.style.display = "block";
        try { _wsTeardown = ws.render(container, {}); }
        catch (err) { console.error("ext workspace render failed:", err); }
        Sessions.renderList();
        break;
      }

      default:  // "welcome"
        _setHash("new");
        $("welcome").style.display = "";
        Sessions.renderList();
        if (window.NewSessionView && NewSessionView.onPanelShow) {
          NewSessionView.onPanelShow(params);
        }
        break;
    }

    // Re-apply sidebar active highlight after all rendering is done.
    // renderSection() rebuilds the DOM element, so we stamp active *after*.
    _clearSidebarActive();
    const activeItem = SIDEBAR_ITEMS[view];
    if (activeItem) $(activeItem)?.classList.add("active");
    if (view === "ext-workspace" && params.id) {
      document.querySelector(`[data-ext-workspace="${params.id}"]`)?.classList.add("active");
    }
  }

  // Listen for browser back/forward (or manual hash edits).
  window.addEventListener("hashchange", () => {
    if (CHAT_ONLY) {
      // Editing the hash in place (no reload) is how admins reach #settings
      // from the chat page — run the same unlock prompt as the boot path.
      if (!_isChatHash(location.hash)) {
        _chatOnlyAdminUnlock().catch(err => console.error("chat-only unlock failed:", err));
      }
      return;
    }
    if (_skipNextHashChange) {
      _skipNextHashChange = false;
      return;
    }
    const { view, params } = _parseHash(location.hash);
    _apply(view, params).catch(err => console.error("Router._apply failed:", err));
  });

  // The data-management tab bar is navigation, nothing more: a tab click means
  // the same thing as navigating to that view, so the Router owns the handler.
  const dmTabs = $("data-management-tabs");
  if (dmTabs) {
    dmTabs.addEventListener("click", (e) => {
      const tab = e.target.closest("[data-dm-tab]");
      if (tab) Router.navigate(tab.dataset.dmTab);
    });
  }

  // Extensions request navigation via a CustomEvent so ext.js has no direct
  // dependency on Router. Detail is { view, params } — same shape as navigate().
  document.addEventListener("clacky:ext:navigate", (e) => {
    const { view, params } = e.detail || {};
    if (!view) return;
    _apply(view, params || {}).catch(err => console.error("Router._apply failed:", err));
  });

  return {
    get current() { return _current; },
    get params()  { return _params; },

    /** Navigate to a view. This is the only way panels should change. */
    navigate(view, params = {}) {
      // Chat-only has exactly one view; stray links (brand logo, sidebar
      // shortcuts) must never leave the chat pane.
      if (CHAT_ONLY && view !== "session") return;
      // Fire-and-forget: _apply is async (may fetch /api/sessions/:id), but
      // navigate() keeps a sync signature so all existing call sites are
      // unaffected. Errors are logged; UI falls back to welcome on missing id.
      _apply(view, params).catch(err => console.error("Router._apply failed:", err));
    },

    /** Restore state from current URL hash (called once on boot after data loads). */
    restoreFromHash() {
      const { view, params } = _parseHash(location.hash);
      _apply(view, params).catch(err => console.error("Router._apply failed:", err));
    },

    /** Pure hash → { view, params } resolution, including deep-link parsing.
     *  Exported so the routing rules can be tested without a DOM. */
    parseHash: _parseHash,
  };
})();

Clacky.Router = Router;

// ── Modal utility ─────────────────────────────────────────────────────────
const Modal = (() => {
  // Modals are static markup with data-i18n buttons. Auth can open one before
  // boot's applyAll() runs, which would leave English labels next to a
  // translated message — translate the overlay right before showing it.
  function _show(overlay) {
    if (typeof I18n !== "undefined" && I18n.applyAll) I18n.applyAll(overlay);
    overlay.style.display = "flex";
  }

  /** Show a yes/no confirmation dialog. Returns a Promise<boolean>. */
  function confirm(message) {
    return new Promise(resolve => {
      const overlay = $("modal-overlay");
      $("modal-message").textContent = message;
      $("modal-skip-label").style.display = "none";
      $("modal-skip-cb").checked = false;
      if (overlay.parentNode !== document.body || overlay.nextSibling) {
        document.body.appendChild(overlay);
      }
      _show(overlay);

      const cleanup = (result) => {
        overlay.style.display = "none";
        $("modal-yes").onclick = null;
        $("modal-no").onclick  = null;
        resolve(result);
      };
      $("modal-yes").onclick = () => cleanup(true);
      $("modal-no").onclick  = () => cleanup(false);
    });
  }

  /**
   * Like confirm(), but shows a "don't show again" checkbox.
   * If localStorage[storageKey] === "1", resolves true immediately.
   * Returns Promise<boolean>.
   */
  function confirmOnce(storageKey, message, skipLabel) {
    if (localStorage.getItem(storageKey) === "1") return Promise.resolve(true);

    return new Promise(resolve => {
      const overlay = $("modal-overlay");
      $("modal-message").textContent   = message;
      $("modal-skip-text").textContent = skipLabel;
      $("modal-skip-cb").checked       = false;
      $("modal-skip-label").style.display = "flex";
      if (overlay.parentNode !== document.body || overlay.nextSibling) {
        document.body.appendChild(overlay);
      }
      _show(overlay);

      const cleanup = (result) => {
        overlay.style.display = "none";
        $("modal-skip-label").style.display = "none";
        $("modal-yes").onclick = null;
        $("modal-no").onclick  = null;
        if (result && $("modal-skip-cb").checked) {
          localStorage.setItem(storageKey, "1");
        }
        resolve(result);
      };
      $("modal-yes").onclick = () => cleanup(true);
      $("modal-no").onclick  = () => cleanup(false);
    });
  }

  /**
   * Like confirm(), but shows an extra opt-in checkbox (unchecked by default).
   * Resolves { ok, checked } so the caller can act on both the decision and
   * the checkbox state.
   */
  function confirmWithCheckbox(message, checkboxLabel) {
    return new Promise(resolve => {
      const overlay = $("modal-overlay");
      $("modal-message").textContent   = message;
      $("modal-skip-text").textContent = checkboxLabel;
      $("modal-skip-cb").checked       = false;
      $("modal-skip-label").style.display = "flex";
      if (overlay.parentNode !== document.body || overlay.nextSibling) {
        document.body.appendChild(overlay);
      }
      _show(overlay);

      const cleanup = (ok) => {
        overlay.style.display = "none";
        $("modal-skip-label").style.display = "none";
        $("modal-yes").onclick = null;
        $("modal-no").onclick  = null;
        resolve({ ok, checked: ok && $("modal-skip-cb").checked });
      };
      $("modal-yes").onclick = () => cleanup(true);
      $("modal-no").onclick  = () => cleanup(false);
    });
  }
  function prompt(message, defaultValue = "", options = {}) {
    // A prompt that gates boot (the access-key check) has no valid cancel:
    // dismissing it leaves the app half-started, so the button must not exist.
    const cancelable = options.cancelable !== false;
    // An async validator keeps the dialog open until the input is accepted:
    // it returns an error string to display, or null when the value is fine.
    const validate = options.validate;
    return new Promise(resolve => {
      const overlay = $("prompt-modal-overlay");
      $("prompt-modal-message").textContent = message;
      const input = $("prompt-modal-input");
      const okBtn = $("prompt-modal-ok");
      const errorEl = $("prompt-modal-error");
      input.value = defaultValue;
      $("prompt-modal-cancel").style.display = cancelable ? "" : "none";

      const showError = (text) => {
        errorEl.textContent = text || "";
        errorEl.style.display = text ? "" : "none";
        input.classList.toggle("is-invalid", !!text);
      };
      // Callers that already know why they are asking (e.g. a locked-out
      // access key) seed the error so the reason shows on open, not only
      // after the first submit.
      showError(options.error || "");

      // Re-attach to <body> end so it stacks above dynamically-appended overlays.
      if (overlay.parentNode !== document.body || overlay.nextSibling) {
        document.body.appendChild(overlay);
      }
      _show(overlay);
      
      // Auto-focus and select all text
      setTimeout(() => {
        input.focus();
        input.select();
      }, 50);

      let submitting = false;
      const cleanup = (result) => {
        $("prompt-modal-overlay").style.display = "none";
        $("prompt-modal-cancel").style.display = "";
        $("prompt-modal-ok").onclick = null;
        $("prompt-modal-cancel").onclick = null;
        $("prompt-modal-ok").disabled = false;
        input.onkeydown = null;
        unbindEnter();
        showError("");
        resolve(result);
      };

      const submit = async () => {
        if (submitting) return;
        const value = input.value.trim() || null;
        if (!validate) return cleanup(value);
        submitting = true;
        okBtn.disabled = true;
        let problem = null;
        try {
          problem = await validate(value);
        } finally {
          submitting = false;
          okBtn.disabled = false;
        }
        if (problem) {
          showError(problem);
          input.focus();
          input.select();
          return;
        }
        cleanup(value);
      };

      okBtn.onclick = submit;
      $("prompt-modal-cancel").onclick = () => cleanup(null);

      const unbindEnter = IME.bindEnter(input, submit);
      input.onkeydown = (e) => {
        if (e.key === "Escape" && cancelable) cleanup(null);
      };
    });
  }

  /** Show a rename dialog. Returns a Promise<string|null>.
   * @param {string} currentName - pre-filled value
   * @param {string} [labelI18nKey] - i18n key for the field label (default: sessions.modal.name)
   */
  function rename(currentName = "", labelI18nKey = "sessions.modal.name") {
    return new Promise(resolve => {
      const overlay = $("rename-modal-overlay");
      const input = $("rename-modal-input");
      // Update label text dynamically
      const labelSpan = overlay.querySelector("label[for='rename-modal-input'] span[data-i18n]");
      if (labelSpan) {
        labelSpan.dataset.i18n = labelI18nKey;
        labelSpan.textContent = I18n.t(labelI18nKey);
      }
      input.value = currentName;
      input.classList.remove("input-error");
      // Re-attach to <body> end so it stacks above dynamically-appended overlays.
      if (overlay.parentNode !== document.body || overlay.nextSibling) {
        document.body.appendChild(overlay);
      }
      _show(overlay);
      
      setTimeout(() => {
        input.focus();
        input.select();
      }, 50);

      const cleanup = (result) => {
        $("rename-modal-overlay").style.display = "none";
        $("rename-modal-save").onclick = null;
        $("rename-modal-cancel").onclick = null;
        $("rename-modal-overlay").onclick = null;
        input.onkeydown = null;
        input.oninput = null;
        unbindEnter();
        resolve(result);
      };

      const saveHandler = () => {
        const newName = input.value.trim();
        if (!newName) {
          input.classList.add("input-error");
          input.focus();
          return;
        }
        cleanup(newName === currentName ? null : newName);
      };

      input.oninput = () => input.classList.remove("input-error");

      $("rename-modal-save").onclick = saveHandler;
      $("rename-modal-cancel").onclick = () => cleanup(null);

      const unbindEnter = IME.bindEnter(input, saveHandler);
      input.onkeydown = (e) => {
        if (e.key === "Escape") cleanup(null);
      };

      // Close on overlay click
      $("rename-modal-overlay").onclick = (e) => {
        if (e.target.id === "rename-modal-overlay") cleanup(null);
      };
    });
  }

  return { confirm, confirmOnce, confirmWithCheckbox, prompt, rename };
})();

Clacky.Modal = Modal;

// ── Toast helper ──────────────────────────────────────────────────────────
// Non-blocking notification stack. Replaces alert() for success/error/info
// feedback. Supports an optional action button (e.g. "Go check").
//
//   Modal.toast("Saved")
//   Modal.toast("Failed: …", "error")
//   Modal.toast("Restored", "success", { action: { label: "Go", onClick } })
Modal.toast = function (message, typeOrOptions = "info", maybeOptions = {}) {
  const opts = typeof typeOrOptions === "object"
    ? typeOrOptions
    : { type: typeOrOptions, ...maybeOptions };
  const type     = opts.type     || "info";
  const duration = opts.duration ?? (type === "error" ? 6000 : 3500);
  const action   = opts.action;

  const stack = document.getElementById("toast-stack");
  if (!stack) { console.warn("[toast] #toast-stack missing"); return; }

  const icons = {
    success: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" width="16" height="16"><polyline points="20 6 9 17 4 12"/></svg>',
    error:   '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" width="16" height="16"><circle cx="12" cy="12" r="10"/><line x1="12" y1="8" x2="12" y2="12"/><line x1="12" y1="16" x2="12.01" y2="16"/></svg>',
    warning: '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" width="16" height="16"><path d="M10.29 3.86 1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12.01" y2="17"/></svg>',
    info:    '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" width="16" height="16"><circle cx="12" cy="12" r="10"/><line x1="12" y1="16" x2="12" y2="12"/><line x1="12" y1="8" x2="12.01" y2="8"/></svg>'
  };

  const escape = s => String(s ?? "")
    .replace(/&/g, "&amp;").replace(/</g, "&lt;")
    .replace(/>/g, "&gt;").replace(/"/g, "&quot;");

  const el = document.createElement("div");
  el.className = "toast toast-" + type;
  el.setAttribute("role", type === "error" ? "alert" : "status");
  el.innerHTML =
    '<span class="toast-icon">' + (icons[type] || icons.info) + '</span>' +
    '<div class="toast-body">' +
      '<div class="toast-message">' + escape(message) + '</div>' +
      (action ? '<button type="button" class="toast-action">' + escape(action.label) + '</button>' : '') +
    '</div>' +
    '<button type="button" class="toast-close" aria-label="Close">' +
      '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" width="14" height="14"><line x1="18" y1="6" x2="6" y2="18"/><line x1="6" y1="6" x2="18" y2="18"/></svg>' +
    '</button>';

  let timer = null;
  const dismiss = () => {
    if (timer) { clearTimeout(timer); timer = null; }
    el.classList.add("toast-leave");
    el.addEventListener("animationend", () => el.remove(), { once: true });
  };

  el.querySelector(".toast-close").onclick = dismiss;
  if (action) {
    el.querySelector(".toast-action").onclick = () => {
      try { action.onClick && action.onClick(); } finally { dismiss(); }
    };
  }
  el.onmouseenter = () => { if (timer) { clearTimeout(timer); timer = null; } };
  el.onmouseleave = () => { if (duration > 0) timer = setTimeout(dismiss, 1500); };

  stack.appendChild(el);
  if (duration > 0) timer = setTimeout(dismiss, duration);
};

// ── Confirmation modal ────────────────────────────────────────────────────
function showConfirmModal(confId, message) {
  $("modal-message").textContent   = message;
  $("modal-overlay").style.display = "flex";

  const answer = result => {
    $("modal-overlay").style.display = "none";
    WS.send({ type: "confirmation", session_id: Sessions.activeId, id: confId, result });
  };
  $("modal-yes").onclick = () => answer("yes");
  $("modal-no").onclick  = () => answer("no");
}


// ── WS event dispatcher ───────────────────────────────────────────────────
// Moved to ws-dispatcher.js.

// ── Image & file attachments ──────────────────────────────────────────────
// Moved to sessions.js (Composer section — _initComposer() in Sessions.init()).
// All state (_pendingImages/_pendingFiles), helpers (_addAttachmentFile/etc.),
// preview rendering, and sendMessage() now live there as private members.

// ── DOM event listeners ───────────────────────────────────────────────────
// Sidebar toggle (with mobile overlay support)
// Persist the desktop sidebar visibility so a hard refresh keeps the user's
// last state instead of always snapping back to "open". (Matches the treatment
// already given to sidebar *width*, the aside panel, and the todo panel.)
const _SIDEBAR_HIDDEN_KEY = "clacky-sidebar-hidden";
const _mobileLayout = window.matchMedia("(max-width: 768px)");
// Desktop sidebar state remembered while narrow, so widening restores it.
let _sidebarOpenBeforeMobile = null;

function _isMobile() { return _mobileLayout.matches; }

// The narrow viewport's drawer is temporary; only desktop visibility is a
// lasting preference and may overwrite localStorage.
function _persistSidebarVisibility(hidden) {
  if (_isMobile()) return;
  try { localStorage.setItem(_SIDEBAR_HIDDEN_KEY, hidden ? "1" : "0"); } catch (_e) { /* ignore */ }
}

function _closeSidebar() {
  $("sidebar").classList.add("hidden");
  $("sidebar-overlay").classList.remove("active");
  _persistSidebarVisibility(true);
}

function _openSidebar() {
  $("sidebar").classList.remove("hidden");
  $("sidebar-overlay").classList.toggle("active", _isMobile());
  _persistSidebarVisibility(false);
}

function _toggleSidebar() {
  const isHidden = $("sidebar").classList.contains("hidden");
  isHidden ? _openSidebar() : _closeSidebar();
}

if ($("btn-toggle-sidebar")) {
  $("btn-toggle-sidebar").addEventListener("click", _toggleSidebar);
}

// Tap overlay to close sidebar on mobile
$("sidebar-overlay").addEventListener("click", _closeSidebar);

// ── Sidebar resize ──────────────────────────────────────────────────────
(function _initSidebarResize() {
  const sidebar = $("sidebar");
  const handle = $("sidebar-resize-handle");
  if (!sidebar || !handle) return;

  const MIN_W = 14.5;  // rem
  const MAX_W = 32;  // rem
  const baseFontSize = parseFloat(getComputedStyle(document.documentElement).fontSize);
  // The width lives on #app so the header's session divider tracks the same
  // edge as the sidebar (see the Sidebar section in app.css).
  const appRoot = $("app");
  const setWidth = (rem) => appRoot.style.setProperty("--sidebar-width", rem + "rem");

  let startX = 0;
  let startW = 0;

  // Restore saved width
  const saved = localStorage.getItem("clacky-sidebar-width");
  if (saved) {
    const w = parseFloat(saved);
    if (w >= MIN_W && w <= MAX_W) {
      setWidth(w);
    }
  }

  function _getWidth() {
    return parseFloat(getComputedStyle(sidebar).getPropertyValue("--sidebar-width"));
  }

  handle.addEventListener("mousedown", (e) => {
    e.preventDefault();
    startX = e.clientX;
    startW = _getWidth();
    handle.classList.add("active");
    document.body.style.cursor = "col-resize";
    document.body.style.userSelect = "none";
  });

  document.addEventListener("mousemove", (e) => {
    if (!handle.classList.contains("active")) return;
    const dx = (e.clientX - startX) / baseFontSize;
    const newW = Math.min(MAX_W, Math.max(MIN_W, startW + dx));
    setWidth(newW);
  });

  document.addEventListener("mouseup", () => {
    if (!handle.classList.contains("active")) return;
    handle.classList.remove("active");
    document.body.style.cursor = "";
    document.body.style.userSelect = "";
    localStorage.setItem("clacky-sidebar-width", _getWidth());
  });
})();

// On mobile: start with sidebar hidden, keeping the stored desktop
// preference so widening the window can restore it.
// On desktop: restore the user's last sidebar visibility (persisted).
if (_isMobile()) {
  try {
    _sidebarOpenBeforeMobile = localStorage.getItem(_SIDEBAR_HIDDEN_KEY) !== "1";
  } catch (_e) {
    _sidebarOpenBeforeMobile = true;
  }
  _closeSidebar();
} else {
  try {
    if (localStorage.getItem(_SIDEBAR_HIDDEN_KEY) === "1") _closeSidebar();
  } catch (_e) { /* ignore */ }
}

// Crossing into the mobile breakpoint turns the sidebar into a fixed drawer;
// close an open desktop sidebar so it never covers content, then restore the
// saved desktop state when the viewport widens again.
_mobileLayout.addEventListener?.("change", (e) => {
  if (e.matches) {
    _sidebarOpenBeforeMobile = !$("sidebar").classList.contains("hidden");
    if (_sidebarOpenBeforeMobile) _closeSidebar();
    return;
  }
  if (_sidebarOpenBeforeMobile === null) return;
  _sidebarOpenBeforeMobile ? _openSidebar() : _closeSidebar();
  _sidebarOpenBeforeMobile = null;
});

// On mobile: auto-close sidebar when switching sessions/pages
function _mobileCloseSidebar() {
  if (_isMobile()) _closeSidebar();
}
// Expose for use in sessions.js (rename/delete dialogs need to close sidebar first)
window.mobileCloseSidebar = _mobileCloseSidebar;

// ── Mobile soft-keyboard viewport ─────────────────────────────────────────
// iOS/Android keyboards resize only the visual viewport, so a 100dvh layout
// keeps the composer underneath the keyboard. Mirror the visual viewport into
// --app-viewport-height, consumed by the mobile body rule in app.css.
(() => {
  const vv = window.visualViewport;
  if (!vv) return;

  function syncViewportHeight() {
    // offsetTop is non-zero while the browser pans inside the visual viewport,
    // so add it back to keep the layout bottom on the visible bottom edge.
    document.documentElement.style.setProperty("--app-viewport-height", (vv.height + vv.offsetTop) + "px");
  }

  syncViewportHeight();
  vv.addEventListener("resize", syncViewportHeight);
  vv.addEventListener("scroll", syncViewportHeight);
})();

// ── New session controls ───────────────────────────────────────────────────
// Moved to sessions.js (_initNewSessionControls, called from Sessions.init()).

// ── Session search bar ─────────────────────────────────────────────────────
// Moved to sessions.js (_initSearch in Sessions.init()).

// ── Theme / session-scoped message panel bindings ──────────────────────────

// btn-delete-session, #messages scroll-to-top (load history), and btn-interrupt
// moved to sessions.js (_initMessageHistory in Sessions.init()).

// btn-send, btn-attach, image-file-input change, input-area drag/drop, and
// user-input paste handlers moved to sessions.js (_initComposer).


// ── Skill autocomplete + composer bindings ───────────────────────────────
// Moved to skills.js (SkillAC IIFE, initialized from SkillAC.init()).


// ── Boot ──────────────────────────────────────────────────────────────────
Sidebar.init();
Settings.init();
Channels.init();
Sessions.init();
ChatNavigator.init();

// Boot sequence:
//   1. Brand check    — shows a dismissible top banner if license activation is needed.
//                       Never blocks boot; user can activate at any time via the banner.
//   2. Onboard check  — first-run setup (key_setup / soul_setup)
//   3. Normal UI boot — WS + sessions + tasks + skills
//
// key_setup  → hard block: shows full-screen setup-panel (language + API key).
//              On success, setup-panel auto-launches /onboard session then boots UI.
// soul_setup → soft: auto-launches /onboard session and boots UI immediately.
//              No blocking panel shown.

window.bootAfterBrand = async function() {
  const { needsOnboard, phase } = await Onboard.check();
  // key_setup blocks boot entirely; onboard.js calls _bootUI() when done.
  if (needsOnboard && phase === "key_setup") return;

  // Initialize skill autocomplete
  if (!CHAT_ONLY) SkillAC.init();

  // soul_setup: Onboard.check() already launched the session and called _bootUI().
  // For any other state, boot normally here.
  if (!needsOnboard) {
    // Auth already checked at app boot — safe to make API calls
    WS.connect();
    if (!CHAT_ONLY) {
      Tasks.load();
      Skills.load();
    }
  }

  if (CHAT_ONLY) window.startChatOnlySession();
};

// Chat-only: every page load starts a fresh session and lands in the chat
// pane. The server renames it from the first message the visitor sends.
window.startChatOnlySession = async function() {
  if (window._chatOnlySessionStarted) return;
  window._chatOnlySessionStarted = true;
  if (Sessions.activeId) return;
  try {
    await Sessions.create();
    $("user-input")?.focus();
  } catch (err) {
    console.error("chat-only session creation failed:", err);
  }
};

// Chat-only: any non-chat hash is the admin entry — ask for the access key,
// then reload into that route (the server sees the cookie on reload and
// renders the full UI). Cancelling drops back to the plain chat address.
let _chatOnlyUnlockPending = false;
function _chatOnlyAdminUnlock() {
  if (_chatOnlyUnlockPending) return Promise.resolve();
  _chatOnlyUnlockPending = true;
  return Auth.chatOnlyUnlock().then((unlocked) => {
    if (unlocked) {
      location.reload();
    } else {
      location.replace(location.pathname + location.search);
    }
  }).finally(() => {
    _chatOnlyUnlockPending = false;
  });
}

(async () => {
  if (CHAT_ONLY) document.body.classList.add("chat-only");

  if (CHAT_ONLY && !_isChatHash(location.hash)) {
    await _chatOnlyAdminUnlock();
    return;
  }

  // Auth check MUST run first — all API calls depend on it
  const authOk = await Auth.check();
  if (!authOk) {
    // User cancelled auth prompt — stop boot
    return;
  }

  // Brand.check() now only shows a top banner when activation is needed;
  // it never returns true to block boot, so we always continue to bootAfterBrand().
  await Brand.check();
  await window.bootAfterBrand();
})();

// ── Image Lightbox ────────────────────────────────────────────────────────────
// Global lightbox: click a sent image, a pending attachment thumbnail or any
// image rendered from Markdown (generated images included) to open; wheel and
// drag inspect details, while backdrop, ✕ and ESC close it.
(function () {
  const IMAGE_SELECTOR = ".msg-image-thumb, .img-preview-thumb, .msg-assistant img";
  let _overlay = null;
  let _zoomController = null;
  let _backdropPointer = null;

  function _zoomButton(label, content) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "img-lightbox-zoom-btn";
    button.title = label;
    button.setAttribute("aria-label", label);
    button.innerHTML = content;
    return button;
  }

  function _isLocalDeployment() {
    return ["localhost", "127.0.0.1", "::1"].includes(window.location.hostname);
  }

  // Markdown images rewritten by FileProcessor point at /api/local-image with
  // the original path in the query string; recover it for the file actions.
  function _localPath(src) {
    let url;
    try { url = new URL(src, window.location.href); } catch (_) { return ""; }
    if (url.pathname !== "/api/local-image") return "";

    let path = url.searchParams.get("path") || "";
    if (/^file:\/\//i.test(path)) path = path.replace(/^file:\/\//i, "");
    if (!path) return "";
    if (path.indexOf("%") !== -1) {
      try { path = decodeURIComponent(path); } catch (_) { /* literal % in name */ }
    }
    if (/^\/[A-Za-z]:[\\/]/.test(path)) path = path.substring(1);
    return path;
  }

  function _textButton(label, title, onClick) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "img-lightbox-text-btn";
    button.textContent = label;
    button.title = title || label;
    button.setAttribute("aria-label", button.title);
    button.addEventListener("click", onClick);
    return button;
  }

  // File actions ride in the zoom toolbar so the lightbox keeps a single bar.
  function _fileActions(path) {
    const nodes = [];

    const sep = document.createElement("span");
    sep.className = "img-lightbox-sep";
    nodes.push(sep);

    const copyBtn = _textButton(I18n.t("workspace.copyPath"), path, function () {
      navigator.clipboard.writeText(path).then(
        function () {
          // Lock the width so the shorter label doesn't shift the toolbar.
          copyBtn.style.minWidth = copyBtn.getBoundingClientRect().width + "px";
          copyBtn.textContent = I18n.t("workspace.copied");
          copyBtn.classList.add("is-copied");
          setTimeout(function () {
            copyBtn.style.minWidth = "";
            copyBtn.textContent = I18n.t("workspace.copyPath");
            copyBtn.classList.remove("is-copied");
          }, 1500);
        },
        () => Modal.toast(I18n.t("workspace.copyFailed"), "error")
      );
    });
    nodes.push(copyBtn);

    // Absolute paths only: "~/…" needs the server to expand, and only a local
    // deployment can act on the file at all.
    if (!_isLocalDeployment() || !/^(\/|[A-Za-z]:[\\/])/.test(path)) return nodes;

    nodes.push(_textButton(I18n.t("workspace.open"), I18n.t("workspace.open"), function () {
      if (window.Clacky && Clacky.WorkspaceView && Clacky.WorkspaceView.openFile(path)) _close();
    }));

    nodes.push(_textButton(I18n.t("workspace.revealInFinder"), path, function () {
      Promise.resolve(Clacky.Workspace.revealFile({ path: path })).catch(function () {
        Modal.toast(I18n.t("workspace.revealFailed"), "error");
      });
    }));

    return nodes;
  }

  function _open(src, alt) {
    if (_overlay) return;
    _overlay = document.createElement("div");
    _overlay.className = "img-lightbox";

    const close = document.createElement("span");
    close.className = "img-lightbox-close";
    close.title = "Close";
    close.textContent = "✕";

    const image = document.createElement("img");
    image.src = src;
    image.alt = alt || "image";
    image.draggable = false;

    const toolbar = document.createElement("div");
    toolbar.className = "img-lightbox-toolbar";
    const zoomOut = _zoomButton(I18n.t("workspace.zoomOut"), "−");
    const level = document.createElement("span");
    level.className = "img-lightbox-zoom-level";
    const zoomIn = _zoomButton(I18n.t("workspace.zoomIn"), "+");
    const fit = _zoomButton(
      I18n.t("workspace.zoomFit"),
      '<svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M8 3H5a2 2 0 0 0-2 2v3"/><path d="M16 3h3a2 2 0 0 1 2 2v3"/><path d="M16 21h3a2 2 0 0 0 2-2v-3"/><path d="M8 21H5a2 2 0 0 1-2-2v-3"/></svg>'
    );
    toolbar.append(zoomOut, level, zoomIn, fit);

    _overlay.appendChild(close);
    _overlay.appendChild(image);
    _overlay.appendChild(toolbar);
    const localPath = _localPath(src);
    if (localPath) toolbar.append.apply(toolbar, _fileActions(localPath));

    close.addEventListener("click", _close);

    // A drag can finish outside the image and make the browser synthesize a
    // click on the backdrop. Close only when the whole pointer gesture belongs
    // to the backdrop, never from the click generated after image panning.
    _overlay.addEventListener("pointerdown", function(e) {
      _backdropPointer = e.target === _overlay ? e.pointerId : null;
    });
    _overlay.addEventListener("pointerup", function(e) {
      const closesBackdrop = e.pointerId === _backdropPointer && e.target === _overlay;
      _backdropPointer = null;
      if (closesBackdrop) _close();
    });
    _overlay.addEventListener("pointercancel", function(e) {
      if (e.pointerId === _backdropPointer) _backdropPointer = null;
    });

    document.body.appendChild(_overlay);

    _zoomController = ImageZoom.create({
      viewport: _overlay,
      image,
      fitPadding: 0.9,
      panOnImageOnly: true,
      onChange(state) {
        level.textContent = Math.round(state.scale * 100) + "%";
        zoomOut.disabled = !state.canZoomOut;
        zoomIn.disabled = !state.canZoomIn;
      },
    });
    zoomOut.addEventListener("click", _zoomController.zoomOut);
    zoomIn.addEventListener("click", _zoomController.zoomIn);
    fit.addEventListener("click", _zoomController.reset);
  }

  function _close() {
    _backdropPointer = null;
    if (_zoomController) { _zoomController.destroy(); _zoomController = null; }
    if (_overlay) { _overlay.remove(); _overlay = null; }
  }

  // ESC key closes lightbox
  document.addEventListener("keydown", function (e) {
    if (e.key === "Escape") _close();
  });

  // Event delegation covers sent images and local image attachments waiting
  // in either composer. File cards and reference chips are intentionally out.
  document.addEventListener("click", function (e) {
    if (e.target.matches(IMAGE_SELECTOR)) {
      _open(e.target.src, e.target.alt);
    }
  });
})();

// Session Info Bar (model switcher + working-directory switcher) moved to sessions.js

// Logo hover shake with debounce
(function () {
  const logo = document.getElementById('header-logo-img');
  if (!logo) return;
  let timer = null;
  logo.addEventListener('mouseenter', function () {
    clearTimeout(timer);
    timer = setTimeout(function () {
      logo.style.animation = 'none';
      logo.offsetHeight;
      logo.style.animation = 'logo-shake 0.5s ease';
    }, 100);
  });
  logo.addEventListener('mouseleave', function () {
    clearTimeout(timer);
  });
  logo.addEventListener('animationend', function () {
    logo.style.animation = 'none';
  });
})();

