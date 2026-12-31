// ── Advisor recommendations bar + settings toggle ─────────────────────
//
// Recommendation card rendered at the tail of the message stream, right
// after the last assistant reply. It is not mounted into a host slot: the
// stream is cleared and re-filled on every session switch (and messages are
// appended live), so the card node is re-asserted as the stream's last child
// from a MutationObserver. Card state is keyed by session id - each
// session's recommendations live in their own bucket, so switching sessions
// never leaks one session's card into another (and switching back restores
// it). The ✕ button dismisses
// the card for the rest of the current round only - the next round's
// pending event resets the flag, so recommendations return without a
// page refresh. Clicking an option fills the input box so the user can
// review (or edit) before sending. Nothing is executed automatically.
//
// settings.tabs + settings.body: an "Advisor" tab with a master on/off
// switch, persisted to ~/.clacky/advisor.yml via /api/ext/advisor/*.
// Turning it off hides the card immediately (shared state below) and stops
// the hooks from generating recommendations on future rounds; turning it
// back on is always one click away.
//
// i18n: this extension owns its strings — the plugin dictionary below is
// the single source of truth, so the host i18n.js is never touched.
//
// Native DOM + textContent everywhere so LLM output can never inject HTML.
// ─────────────────────────────────────────────────────────────────────────

(() => {
  if (!window.Clacky || !Clacky.ext || !Clacky.ext.subscribe) return;

  const DICT = {
    en: {
      "advisor.title":          "Next suggestions",
      "advisor.dismiss":        "Dismiss this round",
      "advisor.pending":        "Generating suggestions…",
      "advisor.error":          "Failed to generate suggestions",
      "advisor.empty":          "No suggestions available, try again later",
      "advisor.settingsTab":    "Suggestions",
      "advisor.settingsTitle":  "Work Suggestions",
      "advisor.settingsDesc":   "Recommends next steps after each task round. Turn off to stop generating; re-enable anytime.",
      "advisor.settingsEnabled": "Enable work suggestions",
      "advisor.settingsHint":   "Recommends next steps after each round",
      "advisor.sendNow":        "Send now",
      "advisor.settingsFailed": "Operation failed, please retry",
    },
    zh: {
      "advisor.title":          "接下来建议",
      "advisor.dismiss":        "收起本次",
      "advisor.pending":        "正在生成建议…",
      "advisor.error":          "建议生成失败",
      "advisor.empty":          "未能生成建议，请稍后重试",
      "advisor.settingsTab":    "工作建议",
      "advisor.settingsTitle":  "工作建议",
      "advisor.settingsDesc":   "每轮任务结束后推荐下一步工作。关闭后不再生成建议，可随时重新打开。",
      "advisor.settingsEnabled": "启用工作建议",
      "advisor.settingsHint":   "每轮任务结束后推荐下一步工作",
      "advisor.sendNow":        "直接发送",
      "advisor.settingsFailed": "操作失败，请重试",
    },
  };

  function t(key, fallback) {
    const lang = (typeof I18n !== "undefined" && I18n.lang) ? I18n.lang() : "zh";
    const v = (DICT[lang] && DICT[lang][key]) || DICT.en[key];
    return v || fallback;
  }

  if (!document.getElementById("advisor-card-style")) {
    const style = document.createElement("style");
    style.id = "advisor-card-style";
    style.textContent = `
      .advisor-card { flex-shrink: 0; max-width: 90%; display: flex; flex-direction: column; gap: 2px; padding: 2px 0 2px 0.75rem; border-left: 2px solid color-mix(in srgb, var(--color-accent-primary) 40%, transparent); }
      .advisor-head { display: flex; align-items: center; justify-content: space-between; gap: 8px; }
      .advisor-title { font-size: 0.75rem; font-weight: 500; color: var(--color-text-tertiary); }
      .advisor-actions { display: flex; align-items: center; gap: 2px; }
      .advisor-close { flex: none; width: 1.125rem; height: 1.125rem; display: inline-flex; align-items: center; justify-content: center; border: none; border-radius: var(--radius-sm); background: transparent; color: var(--color-text-tertiary); cursor: pointer; font-size: 0.6875rem; line-height: 1; padding: 0; opacity: 0; transition: opacity 0.12s; }
      .advisor-card:hover .advisor-close, .advisor-close:focus-visible { opacity: 1; }
      .advisor-close:hover { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent); color: var(--color-accent-primary); }
      .advisor-option { position: relative; display: flex; align-items: center; gap: 8px; width: 100%; text-align: left; padding: 4px 8px; margin-left: -8px; border: none; border-radius: var(--radius-sm); background: transparent; cursor: pointer; font: inherit; transition: background-color 0.12s; }
      .advisor-option:hover { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent); }
      .advisor-option-main { flex: 1; min-width: 0; padding-right: 1.75rem; display: block; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; font-size: 0.875rem; color: var(--color-text-secondary); line-height: 1.5; }
      .advisor-option-action { color: var(--color-text-primary); }
      .advisor-option:hover .advisor-option-action { color: var(--color-accent-primary); }
      .advisor-option-sep { color: var(--color-text-muted, var(--color-text-tertiary)); }
      .advisor-option-reason { font-size: 0.8125rem; color: var(--color-text-tertiary); }
      .advisor-option-send { position: absolute; right: 6px; top: 50%; transform: translateY(-50%); width: 22px; height: 22px; display: inline-flex; align-items: center; justify-content: center; border: none; border-radius: var(--radius-sm); background: transparent; color: var(--color-text-secondary); cursor: pointer; opacity: 0; transition: opacity 0.12s; padding: 0; }
      .advisor-option:hover .advisor-option-send { opacity: 1; }
      .advisor-option-send:hover { background: var(--color-accent-primary); color: #fff; }
      .advisor-error { font-size: 0.75rem; color: var(--color-error, #c0392b); background: var(--color-error-bg, #fef2f2); padding: 6px 8px; border-radius: var(--radius-sm); white-space: pre-wrap; }
      .advisor-pending { font-size: 0.75rem; color: var(--color-text-tertiary); display: flex; align-items: center; gap: 8px; }
      .advisor-spinner { width: 12px; height: 12px; flex: none; border: 2px solid var(--color-border-strong, #c9c9c2); border-top-color: transparent; border-radius: 50%; animation: advisor-spin 0.8s linear infinite; }
      @keyframes advisor-spin { to { transform: rotate(360deg); } }
      .advisor-settings-desc { font-size: 13px; color: var(--color-text-secondary); line-height: 1.5; margin: 0 0 12px; }
    `;
    document.head.appendChild(style);
  }

  function normalizeOptions(list) {
    if (!Array.isArray(list)) return [];
    return list
      .filter((o) => o && typeof o.action === "string" && o.action.trim())
      .map((o) => ({ action: o.action.trim(), reason: (o.reason || "").trim() }));
  }

  function fillInput(text) {
    const input = document.getElementById("user-input");
    if (!input || !Clacky.Composer) return;
    Clacky.Composer.setText(input, text);
  }

  // Fill the composer and send immediately. _sendMessage clears the input
  // after dispatching, so no cleanup is needed here.
  function sendNow(text) {
    const input = document.getElementById("user-input");
    const btn = document.getElementById("btn-send");
    if (!input || !btn || !Clacky.Composer) return;
    Clacky.Composer.setText(input, text);
    btn.click();
  }

  function renderOptions(slot, options) {
    options.slice(0, 3).forEach((opt) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "advisor-option";

      const main = document.createElement("span");
      main.className = "advisor-option-main";

      const action = document.createElement("span");
      action.className = "advisor-option-action";
      action.textContent = opt.action;
      main.appendChild(action);

      if (opt.reason) {
        const sep = document.createElement("span");
        sep.className = "advisor-option-sep";
        sep.textContent = " · ";
        const reason = document.createElement("span");
        reason.className = "advisor-option-reason";
        reason.textContent = opt.reason;
        main.appendChild(sep);
        main.appendChild(reason);
      }
      btn.appendChild(main);

      btn.addEventListener("click", () => fillInput(opt.action));

      // One-click send — revealed on hover so the row stays clean.
      const send = document.createElement("span");
      send.className = "advisor-option-send";
      send.setAttribute("role", "button");
      send.tabIndex = 0;
      const sendLabel = t("advisor.sendNow", "直接发送");
      send.setAttribute("aria-label", sendLabel);
      send.setAttribute("data-tooltip", sendLabel);
      send.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" width="12" height="12"><line x1="5" y1="12" x2="19" y2="12"/><polyline points="12 5 19 12 12 19"/></svg>';
      send.addEventListener("click", (e) => {
        e.stopPropagation();
        sendNow(opt.action);
      });
      btn.appendChild(send);

      slot.appendChild(btn);
    });
  }

  // Per-session card state, keyed by sessionId. The bus mirrors every ext.*
  // event regardless of the active session, so each session's card state must
  // live in its own bucket: session A's recommendations stay in A while you
  // view B, and come back when you return to A. roundDismissed: the user hit ✕
  // this round - hide the card and ignore events until the next round's
  // pending event resets the flag.
  //
  // The host's per-session `create(ctx)` runtime can't hold this - it is only
  // allocated during a render pass, and background sessions receive events
  // while they have no render context.
  const sessionStates = new Map();

  function stateFor(sessionId) {
    let s = sessionStates.get(sessionId);
    if (!s) {
      s = { mode: "hidden", options: [], errorMessage: "", roundDismissed: false };
      sessionStates.set(sessionId, s);
    }
    return s;
  }

  function dismiss() {
    const s = sessionStates.get(Clacky.ext.context.sessionId);
    if (!s) return;
    s.roundDismissed = true;
    s.mode = "hidden";
    redraw();
  }
  // Build the card for the given session. Returns null when hidden so the
  // caller removes whatever is currently in the stream.
  function renderContent(ctx) {
    if (!ctx || !ctx.sessionId) return null;
    // Read-only lookup: a session with no advisor event yet has no bucket and
    // renders nothing, so rendering never allocates state.
    const s = sessionStates.get(ctx.sessionId);
    if (!s || s.mode === "hidden") return null;

    const slot = document.createElement("div");
    slot.className = "advisor-card";
    const head = document.createElement("div");
    head.className = "advisor-head";
    const title = document.createElement("div");
    title.className = "advisor-title";
    title.textContent = t("advisor.title", "接下来建议");
    head.appendChild(title);

    const actions = document.createElement("div");
    actions.className = "advisor-actions";

    // ✕ dismiss this round — local only, back after a page refresh.
    const close = document.createElement("button");
    close.type = "button";
    close.className = "advisor-close";
    const closeLabel = t("advisor.dismiss", "收起本次");
    close.setAttribute("aria-label", closeLabel);
    close.setAttribute("data-tooltip", closeLabel);
    close.textContent = "✕";
    close.addEventListener("click", dismiss);
    actions.appendChild(close);

    head.appendChild(actions);
    slot.appendChild(head);

    if (s.mode === "pending") {
      const row = document.createElement("div");
      row.className = "advisor-pending";

      const spinner = document.createElement("div");
      spinner.className = "advisor-spinner";
      row.appendChild(spinner);
      row.appendChild(document.createTextNode(t("advisor.pending", "正在生成建议…")));

      slot.appendChild(row);
      return slot;
    }

    if (s.mode === "error") {
      const row = document.createElement("div");
      row.className = "advisor-error";
      row.textContent = s.errorMessage;
      slot.appendChild(row);
      return slot;
    }

    if (s.options.length > 0) {
      renderOptions(slot, s.options);
    }
    return slot;
  }

  // The card node currently mounted at the tail of #messages (null when
  // hidden). Owned here so the observer below can move it back after the
  // stream appends history or live messages.
  let cardEl = null;
  let streamObserver = null;
  let observedStream = null;

  // Keep cardEl as the stream's last child. Live events and history replay
  // both append into #messages, which would otherwise push the card above
  // the new messages (or drop it entirely when the stream is cleared).
  function watchStream(msgs) {
    if (observedStream === msgs) return;
    if (streamObserver) streamObserver.disconnect();
    streamObserver = new MutationObserver(() => {
      if (!cardEl) return;
      const m = document.getElementById("messages");
      if (!m) return;
      if (cardEl.parentNode !== m || m.lastElementChild !== cardEl) m.appendChild(cardEl);
    });
    streamObserver.observe(msgs, { childList: true });
    observedStream = msgs;
  }

  function nearBottom(msgs) {
    return msgs.scrollHeight - msgs.scrollTop - msgs.clientHeight < 160;
  }

  // Rebuild the card from the active session's state and pin it to the end
  // of the message stream. Called on every advisor event, dismiss, language
  // switch and session switch.
  function redraw() {
    const msgs = document.getElementById("messages");
    if (!msgs) return;
    watchStream(msgs);

    const sid = Clacky.ext.context.sessionId;
    const state = sid ? sessionStates.get(sid) : null;
    const node = sid ? renderContent({ sessionId: sid }) : null;

    // Measured before touching the DOM: the old card may be its own part of
    // the scroll range, so removing it first would inflate the distance.
    const stick = state && state.mode !== "hidden" && nearBottom(msgs);

    if (cardEl) cardEl.remove();
    cardEl = node;
    if (!node) return;

    msgs.appendChild(node);
    if (stick) {
      requestAnimationFrame(() => {
        const m = document.getElementById("messages");
        if (m) m.scrollTop = m.scrollHeight;
      });
    }
  }

  function hideAll() {
    for (const s of sessionStates.values()) {
      s.roundDismissed = true;
      s.mode = "hidden";
    }
    redraw();
  }

  Clacky.ext.subscribe("ext.advisor.pending", (payload) => {
    const sid = payload && payload.sessionId;
    if (!sid) return;
    const s = stateFor(sid);
    s.runId = payload.run_id;
    s.roundDismissed = false;
    s.mode = "pending";
    if (sid === Clacky.ext.context.sessionId) redraw();
  });
  Clacky.ext.subscribe("ext.advisor.recommendations", (payload) => {
    const sid = payload && payload.sessionId;
    const s = sessionStates.get(sid);
    if (!s || s.roundDismissed || s.runId !== payload.run_id) return;
    const opts = normalizeOptions(payload && payload.options);
    if (opts.length === 0) return;
    s.mode = "options";
    s.options = opts;
    if (sid === Clacky.ext.context.sessionId) redraw();
  });
  Clacky.ext.subscribe("ext.advisor.done", (payload) => {
    const sid = payload && payload.sessionId;
    const s = sessionStates.get(sid);
    if (!s || s.roundDismissed || s.runId !== payload.run_id) return;
    const reason = payload && payload.reason;
    if (reason === "error" || reason === "empty") {
      s.mode = "error";
      s.errorMessage = (reason === "error" && payload && payload.message)
        ? t("advisor.error", "建议生成失败") + "：" + payload.message
        : t("advisor.empty", "未能生成建议，请稍后重试");
    } else {
      s.mode = "hidden";
    }
    if (sid === Clacky.ext.context.sessionId) redraw();
  });

  // Session switch: the host announces the new session id after setContext,
  // so rebuild the card for whatever session just became active.
  Clacky.ext.subscribe("session:agent-changed", () => redraw());

  // A new user message starts the next round, so the card for the previous
  // round is stale the moment the user sends. Hide it until the new round's
  // advisor events arrive (pending resets the state).
  Clacky.ext.subscribe("session:user-message", (payload) => {
    const sid = payload && payload.sessionId;
    const s = sid ? sessionStates.get(sid) : null;
    if (!s) return;
    s.mode = "hidden";
    // Drop the run id too: a recommendations event from the round that just
    // ended must not bring the card back if it arrives after the message.
    s.runId = null;
    if (sid === Clacky.ext.context.sessionId) redraw();
  });

  // ── Settings tab: master on/off switch ─────────────────────────────────

  function settingsTab() {
    const btn = document.createElement("button");
    btn.className = "settings-tab page-tab";
    btn.dataset.tab = "advisor";
    btn.textContent = t("advisor.settingsTab", "工作建议");
    return btn;
  }

  function settingsBody() {
    const panel = document.createElement("div");
    panel.className = "settings-tab-content";
    panel.dataset.tabContent = "advisor";
    // Native tabs hide inactive bodies via inline display:none; without this
    // the panel shows on top of the default (Models) tab after a page refresh.
    panel.style.display = "none";

    const section = document.createElement("section");
    section.className = "settings-section";
    const title = document.createElement("div");
    title.className = "settings-section-title";
    const heading = document.createElement("span");
    heading.className = "settings-section-heading";
    heading.innerHTML = '<svg class="settings-section-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 14c.2-1 .7-1.7 1.5-2.5 1-.9 1.5-2.2 1.5-3.5A6 6 0 0 0 6 8c0 1 .2 2.2 1.5 3.5.7.7 1.3 1.5 1.5 2.5"/><path d="M9 18h6"/><path d="M10 22h4"/></svg>';
    const headingLabel = document.createElement("span");
    headingLabel.textContent = t("advisor.settingsTitle", "工作建议");
    heading.appendChild(headingLabel);
    title.appendChild(heading);
    section.appendChild(title);

    const desc = document.createElement("p");
    desc.className = "advisor-settings-desc";
    desc.textContent = t("advisor.settingsDesc",
      "每轮任务结束后推荐下一步工作。关闭后不再生成建议，可随时重新打开。");
    section.appendChild(desc);

    const card = document.createElement("div");
    card.className = "backup-auto-card";
    const row = document.createElement("div");
    row.className = "backup-auto-row";
    const toggle = document.createElement("label");
    toggle.className = "toggle-switch";
    const checkbox = document.createElement("input");
    checkbox.type = "checkbox";
    const slider = document.createElement("span");
    slider.className = "toggle-slider";
    toggle.appendChild(checkbox);
    toggle.appendChild(slider);
    const label = document.createElement("span");
    label.className = "backup-auto-label";
    label.textContent = t("advisor.settingsEnabled", "启用工作建议");
    const hint = document.createElement("span");
    hint.className = "backup-auto-hint";
    hint.textContent = t("advisor.settingsHint", "每轮任务结束后推荐下一步工作");
    row.appendChild(toggle);
    row.appendChild(label);
    row.appendChild(hint);
    card.appendChild(row);
    section.appendChild(card);
    panel.appendChild(section);

    fetch("/api/ext/advisor/status")
      .then((r) => (r.ok ? r.json() : null))
      .then((d) => {
        if (d && typeof d.enabled === "boolean") checkbox.checked = d.enabled;
      })
      .catch(() => {});

    checkbox.addEventListener("change", () => {
      const target = checkbox.checked ? "enable" : "disable";
      checkbox.disabled = true;
      fetch(`/api/ext/advisor/${target}`, { method: "POST" })
        .then((r) => {
          if (!r.ok) throw new Error("HTTP " + r.status);
          return r.json();
        })
        .then((d) => {
          checkbox.checked = !!d.enabled;
          if (!d.enabled) hideAll();
        })
        .catch((err) => {
          console.warn("[Advisor] toggle failed:", err);
          checkbox.checked = !checkbox.checked;
          if (window.Clacky && Clacky.Modal && Clacky.Modal.toast) {
            Clacky.Modal.toast(t("advisor.settingsFailed", "操作失败，请重试"), "error");
          }
        })
        .then(() => { checkbox.disabled = false; });
    });

    return panel;
  }

  // Settings is global app chrome, not a session view — a plain mount is
  // always visible there (settings.tabs/body are not session-scoped slots).
  Clacky.ext.ui.mount("settings.tabs", () => settingsTab(), { order: 300 });
  Clacky.ext.ui.mount("settings.body", () => settingsBody(), { order: 300 });

  // Re-render on language switch: host data-i18n only covers static DOM, the
  // advisor tab/body/card are built dynamically so they must re-run.
  document.addEventListener("langchange", () => {
    const active = document.querySelector("#settings-tabs .settings-tab.active");
    const activeTab = active ? active.dataset.tab : null;
    if (typeof Clacky.ext.refreshSlots === "function") Clacky.ext.refreshSlots();
    redraw();
    if (activeTab) {
      const btn = document.querySelector(`#settings-tabs .settings-tab[data-tab="${activeTab}"]`);
      const panel = document.querySelector(`#settings-body .settings-tab-content[data-tab-content="${activeTab}"]`);
      if (btn) btn.classList.add("active");
      if (panel) { panel.classList.add("active"); panel.style.display = ""; }
    }
  });

  // A panel script loaded after the last render/event pass would never paint
  // until the next one. Force one draw so late-loaded scripts still show the
  // card; no-op when #messages is absent or the session has no state.
  redraw();
})();
