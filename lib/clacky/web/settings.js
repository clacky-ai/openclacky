// settings.js — Settings panel logic
// Handles reading, editing, saving, testing AI model configurations.

const Settings = (() => {
  // Local copy of models loaded from server
  let _models = [];
  // Provider presets loaded from server
  let _providers = [];
  // Provider id selected in the model edit modal (null when "Custom" or unset).
  // Used to opt the request into anthropic_format=true when the user picks
  // the Anthropic provider; other providers leave the flag unset and let the
  // backend's runtime inference decide.
  let _modalSelectedProviderId = null;
  let _modalProviderIsCustom = false;
  let _noVisionTouched = false;  // user clicked the no-vision box; stop auto-filling it
  let _apiFormatSelect = null;
  let _providerSelect = null;
  let _providerFilterSelect = null;
  // Model list pulled from an endpoint for the modal's custom-provider flow:
  // `{ key, models }` where key is base_url+api_key, so editing either field
  // silently discards a list fetched for the previous pair. Filled by the
  // automatic fetch triggered on API-key blur / Base-URL blur / dropdown open.
  let _modalRemoteModels = null;
  // Guards against overlapping fetches (blur → open-dropdown can fire within
  // the same second).
  let _remoteLoadInFlight = false;
  // Live filter text for the model search box; empty = show all.
  let _modelSearchQuery = "";
  // Provider id selected in the model provider filter; empty = show all.
  let _modelProviderFilter = "";
  // Last successfully activated tab. Dynamic extension tabs may be rebuilt
  // while Settings is hidden, so the DOM alone cannot retain this state.
  let _activeTab = "models";
  // Masked web-search keys per provider. Module-level because the provider
  // select and save handlers outlive the initializer that first bound them.
  let _searchKeysMasked = {};

  // ── Public API ──────────────────────────────────────────────────────────────

  function open(options = {}) {
    const targetTab = options.tab || _activeTab;
    if (!_activateTab(targetTab) && targetTab !== "models") _activateTab("models");

    const loadModels = _load();
    const loadMedia  = _loadMedia();
    _loadBrand();
    _loadBrowserStatus();
    _loadDefaultAgent();
    _loadDefaultWorkingDir();
    _initNetworkSettings();
    _initSearchSettings();
    _initPlatformSourceSettings();
    _applyAboutTabVisibility();

    if (options.section) {
      Promise.all([loadModels, loadMedia]).then(() => {
        requestAnimationFrame(() => {
          const section = document.getElementById(options.section);
          if (section) section.scrollIntoView({ behavior: "smooth", block: "start" });
        });
      });
    }
  }

  // ── Data Loading ────────────────────────────────────────────────────────────

  async function _load() {
    const container = document.getElementById("model-cards");
    container.innerHTML = `<div class="settings-loading">${I18n.t("settings.models.loading")}</div>`;
    try {
      // Load config and providers in parallel
      const [configRes, providerRes] = await Promise.all([
        fetch("/api/config"),
        fetch("/api/providers")
      ]);
      const configData   = await configRes.json();
      const providerData = await providerRes.json();
      _models    = configData.models   || [];
      _providers = providerData.providers || [];
      _renderCards();
    } catch (e) {
      container.innerHTML = `<div class="settings-error">${I18n.t("settings.models.error", { msg: e.message })}</div>`;
    }
  }

  // ── Rendering ───────────────────────────────────────────────────────────────

  function _renderCards() {
    const container = document.getElementById("model-cards");
    container.innerHTML = "";

    _renderProviderFilter();

    if (_models.length === 0) {
      container.innerHTML = `<div class="settings-empty">${I18n.t("settings.models.empty")}</div>`;
      return;
    }

    const query = _modelSearchQuery.trim().toLowerCase();
    let filtered = _models.slice();
    if (_modelProviderFilter) {
      filtered = filtered.filter(m => _providerFilterKey(m) === _modelProviderFilter);
    }
    if (query) {
      filtered = filtered.filter(m => _matchesModelSearch(m, query));
    }

    if (filtered.length === 0) {
      container.innerHTML = `<div class="settings-empty">${I18n.t("settings.models.search.noResults")}</div>`;
      return;
    }

    filtered.forEach(m => _renderCard(container, m, _models.indexOf(m)));
  }

  function _renderProviderFilter() {
    const wrap = document.getElementById("model-provider-filter");
    if (!wrap) return;
    const dropdown = wrap.querySelector(".custom-select-dropdown");
    if (!dropdown) return;

    // Count models per provider bucket so the dropdown can sort by usage
    // (most-used providers first), with display name as a stable tiebreaker.
    const counts = new Map();
    const names  = new Map();
    _models.forEach(m => {
      const key = _providerFilterKey(m);
      counts.set(key, (counts.get(key) || 0) + 1);
      if (!names.has(key)) {
        const p = _getProvider(m);
        names.set(key, p ? _providerDisplayName(p) : I18n.t("settings.models.provider.custom"));
      }
    });

    const prev = _providerFilterSelect ? _providerFilterSelect.value : "";
    dropdown.innerHTML = "";
    const all = document.createElement("div");
    all.className = "custom-select-option";
    all.dataset.value = "";
    all.textContent = I18n.t("settings.models.filter.all");
    dropdown.appendChild(all);

    [...names.entries()]
      .sort((a, b) => {
        const diff = (counts.get(b[0]) || 0) - (counts.get(a[0]) || 0);
        return diff !== 0 ? diff : a[1].localeCompare(b[1]);
      })
      .forEach(([key, name]) => {
        const opt = document.createElement("div");
        opt.className = "custom-select-option";
        opt.dataset.value = key;
        opt.textContent = name;
        dropdown.appendChild(opt);
      });

    // Keep the current selection when it still exists, otherwise reset to All.
    if (prev && names.has(prev)) {
      if (_providerFilterSelect) _providerFilterSelect.setValue(prev);
    } else {
      if (_providerFilterSelect) _providerFilterSelect.setValue("");
      _modelProviderFilter = "";
    }
  }

  function _matchesModelSearch(model, query) {
    const haystack = [
      model.model,
      model.remark,
      model.base_url,
      _getProviderName(model)
    ].filter(Boolean).join(" ").toLowerCase();
    return haystack.includes(query);
  }

  function _providerDisplayName(p) {
    if (!p) return I18n.t("settings.models.provider.custom");
    const translated = p.name_key ? I18n.t(p.name_key) : null;
    return (translated && translated !== p.name_key) ? translated : p.name;
  }

  // The remark input is always shown regardless of provider; the typed value
  // is kept so toggling providers never silently drops it. The no-vision
  // override only applies to custom providers - preset capability tables live
  // server-side, so no per-model override is needed there.
  function _syncRemarkField() {
    const input = document.getElementById("model-modal-remark");
    if (input) {
      const field = input.closest(".model-field");
      if (field) field.style.display = "";
    }

    const noVision = document.getElementById("model-modal-no-vision-field");
    if (noVision) noVision.style.display = _modalProviderIsCustom ? "" : "none";
  }

  // Custom endpoints only: pre-fill "no vision" from what the presets declare
  // for the same model name. Unknown or conflicting names leave the box alone.
  function _syncNoVisionFromModel() {
    if (!_modalProviderIsCustom || _noVisionTouched) return;
    const vision = _knownVision(document.getElementById("model-modal-model").value);
    if (vision !== null) document.getElementById("model-modal-no-vision").checked = !vision;
  }

  // "Z-AI/GLM_5.3" → "z-ai-glm-5-3", so relay prefixes/suffixes become plain segments.
  function _modelKey(name) {
    return String(name || "").trim().toLowerCase().replace(/[^a-z0-9]+/g, "-");
  }

  // The longest known name found as whole segments wins: "x-glm-5.3-flash" is glm-5.3-flash, not glm-5.3.
  function _knownVision(name) {
    const key = _modelKey(name);
    if (!key) return null;
    const padded = "-" + key + "-";
    let best = 0;
    let seen = new Set();
    _providers.forEach(p => {
      Object.entries(p.model_capabilities || {}).forEach(([m, caps]) => {
        const known = _modelKey(m);
        if (typeof caps.vision !== "boolean" || known.length < best || !padded.includes("-" + known + "-")) return;
        if (known.length > best) { best = known.length; seen = new Set(); }
        seen.add(caps.vision);
      });
    });
    return seen.size === 1 ? seen.values().next().value : null;
  }

  // Preset providers auto-fill Base URL and Model, which leaves users unsure
  // whether a key alone is enough. Only claim that when it is actually true:
  // a custom endpoint also needs a Base URL and model, and a saved key (edit /
  // duplicate) means there is nothing left to do.
  function _syncApikeyHint() {
    const hint = document.getElementById("model-modal-apikey-hint");
    if (!hint) return;
    const keyInput = document.getElementById("model-modal-apikey");
    const hasKey = !!(keyInput && keyInput.value.trim());
    const isPreset = !_modalProviderIsCustom && !!_modalSelectedProviderId;
    hint.style.display = (isPreset && !hasKey) ? "" : "none";
  }

  // ── Provider OAuth (subscription login) ──────────────────────────────────
  //
  // A provider whose preset declares a device-code login replaces the API Key
  // field with an account panel. Picking the provider *is* the choice of auth
  // method, so there is no second control to switch away from it.
  //
  // The browser never sees a token: the server keeps the credential and this
  // panel only mirrors four states — idle, pending, connected, nokey.
  const OAUTH_ICON_LOGIN = '<svg class="model-oauth-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M15 3h4a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-4"/><polyline points="10 17 15 12 10 7"/><line x1="15" y1="12" x2="3" y2="12"/></svg>';
  const OAUTH_ICON_MONITOR = '<svg class="model-oauth-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="3" width="20" height="14" rx="2" ry="2"/><line x1="8" y1="21" x2="16" y2="21"/><line x1="12" y1="17" x2="12" y2="21"/></svg>';
  const OAUTH_ICON_INFO = '<svg class="model-oauth-icon model-oauth-icon-warn" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><line x1="12" y1="11" x2="12" y2="16"/><line x1="12" y1="8" x2="12.01" y2="8"/></svg>';
  const OAUTH_ICON_OK = '<span class="model-oauth-badge-ok"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"><polyline points="20 6 9 17 4 12"/></svg></span>';

  let _oauthState = "idle";   // idle | checking | pending | connected | nokey
  let _oauthFlow  = null;     // { flow_id, verification_uri_complete, interval }
  let _oauthTimer = null;
  // Which way the row authenticates. A provider that declares a subscription
  // endpoint offers both, so the choice needs its own control — the provider
  // picker alone cannot express it any more.
  let _modalAuthTab = "subscription";   // subscription | key

  // A provider that can be linked by subscription login, whichever tab is
  // active. Drives the tab control's visibility.
  function _oauthCapableProvider() {
    if (_modalProviderIsCustom || !_modalSelectedProviderId) return null;
    const provider = _providers.find(p => p.id === _modalSelectedProviderId);
    return provider && provider.oauth_connection ? provider : null;
  }

  // The provider whose account panel is on screen — only while the
  // subscription tab is selected.
  function _oauthProvider() {
    const provider = _oauthCapableProvider();
    return provider && _modalAuthTab === "subscription" ? provider : null;
  }

  function _syncAuthTabs() {
    const tabs = document.getElementById("model-modal-auth-tabs");
    if (!tabs) return;
    const provider = _oauthCapableProvider();
    tabs.style.display = provider ? "" : "none";
    if (!provider) return;
    tabs.querySelectorAll("[data-auth-tab]").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.authTab === _modalAuthTab);
    });
  }

  // Subscription mode talks to its own endpoint and model alias, so flipping
  // the tab rewrites both fields — the form always shows what saving stores.
  function _applyAuthTabValues(provider) {
    if (!provider) return;
    const conn = provider.oauth_connection;
    const onSub = _modalAuthTab === "subscription" && conn;
    const modelInput = document.getElementById("model-modal-model");
    const baseInput  = document.getElementById("model-modal-baseurl");
    if (modelInput) modelInput.value = onSub ? (conn.default_model || "") : (provider.default_model || "");
    if (baseInput)  baseInput.value  = onSub ? (conn.base_url || "")      : (provider.base_url || "");
    setTimeout(() => _updateModalModelDropdown(), 0);
  }

  function _setAuthTab(tab) {
    const provider = _oauthCapableProvider();
    if (!provider || _modalAuthTab === tab) return;
    _modalAuthTab = tab;
    // A half-finished flow belongs to the tab being left.
    _oauthReset();
    _applyAuthTabValues(provider);
    _syncAuthTabs();
    _syncOAuthPanel();
    _syncApikeyHint();
    _syncApikeyLink();
    _syncRemarkField();
  }

  function _oauthClearTimer() {
    if (_oauthTimer) {
      clearTimeout(_oauthTimer);
      _oauthTimer = null;
    }
  }

  function _oauthReset() {
    _oauthClearTimer();
    _oauthState = "idle";
    _oauthFlow  = null;
  }

  // The apiformat / no-vision fields have their own visibility owners, so the
  // panel must restore whatever it found instead of forcing display:"none" off.
  function _oauthHideField(el, hide) {
    if (!el) return;
    if (hide) {
      if (el.dataset.oauthHide === "1") return;;
      el.dataset.oauthHide = "1";
      el.dataset.oauthPrev = el.style.display;
      el.style.display = "none";
    } else if (el.dataset.oauthHide === "1") {
      el.style.display = el.dataset.oauthPrev || "";
      delete el.dataset.oauthHide;
      delete el.dataset.oauthPrev;
    }
  }

  function _syncOAuthPanel() {
    const panel = document.getElementById("model-modal-oauth-panel");
    if (!panel) return;

    const provider = _oauthProvider();
    _syncAuthTabs();
    ["model-modal-baseurl-field", "model-modal-apikey-field", "model-modal-model-field", "model-modal-apiformat-field"]
      .forEach(id => _oauthHideField(document.getElementById(id), !!provider));

    if (!provider) {
      panel.style.display = "none";
      panel.innerHTML = "";
      _oauthReset();
      _syncOAuthSaveButton();
      return;
    }

    panel.style.display = "";
    _oauthLoad(provider);
  }

  async function _oauthLoad(provider) {
    if (_oauthState === "pending" || _oauthState === "connected" || _oauthState === "nokey") {
      _renderOAuthPanel();
      return;
    }

    _oauthState = "checking";
    _renderOAuthPanel();

    const data = await ModelOAuth.status(provider.id);
    const current = _oauthProvider();
    if (!current || current.id !== provider.id) return;

    if (!data || !data.connected) {
      _oauthState = "idle";
      _renderOAuthPanel();
      return;
    }
    await _oauthProbe(provider.id);
  }

  async function _oauthProbe(providerId) {
    const data = await ModelOAuth.probe(providerId);
    const current = _oauthProvider();
    if (!current || current.id !== providerId) return;

    _oauthState = (data && data.subscription === "none") ? "nokey" : "connected";
    _renderOAuthPanel();
  }

  function _oauthHead(icon, title, desc) {
    return `<div class="model-oauth-head">${icon}
      <div><div class="model-oauth-title">${title}</div>
      <div class="model-oauth-desc">${desc}</div></div>
    </div>`;
  }

  function _oauthBodyHTML(name) {
    if (_oauthState === "checking") {
      return _oauthHead(OAUTH_ICON_LOGIN, I18n.t("settings.models.oauth.title", { provider: name }), I18n.t("settings.models.oauth.desc")) +
        `<div class="model-oauth-status"><span class="model-oauth-spinner"></span>${I18n.t("settings.models.oauth.checking")}</div>`;
    }

    if (_oauthState === "pending") {
      // No code to show: the verification URL carries it, and the authorize
      // page only asks which account to grant. Showing a code the page never
      // displays would send the user hunting for something that is not there.
      return _oauthHead(OAUTH_ICON_MONITOR, I18n.t("settings.models.oauth.pending.title"), I18n.t("settings.models.oauth.pending.desc")) +
        `<div class="model-oauth-foot">
          <span class="model-oauth-status"><span class="model-oauth-spinner"></span>${I18n.t("settings.models.oauth.pending.waiting")}</span>
          <span class="model-oauth-links">
            <button class="model-oauth-link" type="button" data-oauth-act="reopen">${I18n.t("settings.models.oauth.pending.reopen")}</button>
            <button class="model-oauth-link" type="button" data-oauth-act="cancel">${I18n.t("settings.models.oauth.pending.cancel")}</button>
          </span>
        </div>`;
    }

    if (_oauthState === "nokey") {
      return _oauthHead(OAUTH_ICON_INFO, I18n.t("settings.models.oauth.nokey.title", { provider: name }), I18n.t("settings.models.oauth.nokey.desc")) +
        `<div class="model-oauth-foot">
          <span class="model-oauth-meta model-oauth-meta-warn">${I18n.t("settings.models.oauth.nokey.warn")}</span>
          <span class="model-oauth-links">
            <a class="btn-oauth-soft" href="#" data-oauth-act="plan">${I18n.t("settings.models.oauth.nokey.plan")}</a>
            <button class="model-oauth-link" type="button" data-oauth-act="relogin">${I18n.t("settings.models.oauth.relogin")}</button>
          </span>
        </div>`;
    }

    if (_oauthState === "connected") {
      return _oauthHead(OAUTH_ICON_OK, I18n.t("settings.models.oauth.connected.title", { provider: name }), I18n.t("settings.models.oauth.connected.desc")) +
        `<div class="model-oauth-foot">
          <span class="model-oauth-meta"></span>
          <span class="model-oauth-links">
            <button class="model-oauth-link" type="button" data-oauth-act="relogin">${I18n.t("settings.models.oauth.relogin")}</button>
          </span>
        </div>`;
    }

    return _oauthHead(OAUTH_ICON_LOGIN, I18n.t("settings.models.oauth.title", { provider: name }), I18n.t("settings.models.oauth.desc")) +
      `<button class="btn-oauth" type="button" data-oauth-act="login">${I18n.t("settings.models.oauth.btn.login")}</button>`;
  }

  function _renderOAuthPanel() {
    const panel = document.getElementById("model-modal-oauth-panel");
    if (!panel) return;
    const provider = _oauthProvider();
    if (!provider) return;

    panel.innerHTML = `<div class="model-oauth-card">${_oauthBodyHTML(_providerDisplayName(provider))}</div>`;

    panel.querySelectorAll("[data-oauth-act]").forEach(el => {
      el.addEventListener("click", e => {
        e.preventDefault();
        _oauthAction(el.dataset.oauthAct, provider);
      });
    });

    _syncOAuthSaveButton();
  }

  // A row whose account is still being linked has no credential at all, so
  // saving would come back 422. "nokey" is not blocked: a signed-in account
  // without a subscription can be saved and starts working once it subscribes.
  function _oauthSaveBlocked() {
    if (!_oauthProvider()) return false;
    return _oauthState === "idle" || _oauthState === "checking" || _oauthState === "pending";
  }

  function _syncOAuthSaveButton() {
    // Nothing to save until the account is linked: the row would have no
    // credential at all and the request would come back 422.
    const saveBtn = document.getElementById("model-modal-save");
    const footer  = document.querySelector("#model-edit-modal .modal-footer");
    if (!saveBtn || !footer) return;

    const blocked = _oauthSaveBlocked();
    saveBtn.disabled = blocked;

    let hint = footer.querySelector(".modal-footer-hint");
    if (blocked) {
      if (!hint) {
        hint = document.createElement("span");
        hint.className = "modal-footer-hint";
        footer.insertBefore(hint, footer.firstChild);
      }
      hint.textContent = I18n.t("settings.models.oauth.saveHint");
    } else if (hint) {
      hint.remove();
    }
  }

  function _oauthAction(action, provider) {
    if (action === "login" || action === "relogin") { _oauthStart(provider); return; }
    if (action === "cancel") { _oauthReset(); _renderOAuthPanel(); return; }
    if (action === "reopen") { _oauthOpenBrowser(); return; }
    if (action === "plan") {
      // Plans live on the vendor's website account, not on the API platform
      // that website_url points at.
      const url = (provider.oauth_connection && provider.oauth_connection.plan_url) || provider.website_url;
      if (url) window.open(url, "_blank", "noopener");
      return;
    }
  }

  function _oauthOpenBrowser() {
    if (!_oauthFlow) return;
    const url = _oauthFlow.verification_uri_complete || _oauthFlow.verification_uri;
    if (url) window.open(url, "_blank", "noopener");
  }

  async function _oauthStart(provider) {
    _oauthClearTimer();
    _oauthState = "checking";
    _renderOAuthPanel();

    const data = await ModelOAuth.start(provider.id);
    if (!data || !data.ok) {
      _oauthState = "idle";
      _renderOAuthPanel();
      _showModalTestResult(false, (data && data.error) || I18n.t("settings.models.failed"));
      return;
    }

    _oauthFlow = data;
    _oauthState = "pending";
    _renderOAuthPanel();
    _oauthOpenBrowser();
    _oauthSchedulePoll(provider);
  }

  function _oauthSchedulePoll(provider) {
    _oauthClearTimer();
    const seconds = (_oauthFlow && _oauthFlow.interval) || 5;
    _oauthTimer = setTimeout(() => _oauthPoll(provider), seconds * 1000);
  }

  async function _oauthPoll(provider) {
    _oauthTimer = null;
    if (!_oauthFlow || _oauthState !== "pending") return;
    if (!_oauthProvider() || _oauthProvider().id !== provider.id) return;

    const data = await ModelOAuth.poll(_oauthFlow.flow_id);
    if (!data) return;

    if (data.status === "success") {
      _oauthFlow = null;
      await _oauthProbe(provider.id);
      return;
    }

    if (data.status === "expired") {
      _oauthReset();
      _renderOAuthPanel();
      _showModalTestResult(false, I18n.t("settings.models.failed"));
      return;
    }

    if (data.status === "error") {
      _oauthReset();
      _renderOAuthPanel();
      _showModalTestResult(false, data.error || I18n.t("settings.models.failed"));
      return;
    }

    if (data.interval && _oauthFlow) _oauthFlow.interval = data.interval;
    _oauthSchedulePoll(provider);
  }

  function _getProviderName(model) {
    return _providerDisplayName(_getProvider(model));
  }

  function _getProvider(model) {
    // Prefer the saved provider_id (survives custom base_url edits) over
    // a reverse base_url lookup so the card always shows what the user picked.
    // "custom" is the persisted marker for user-added custom entries (also
    // implied by an api_format override): neither should reverse-match a
    // preset — the badge and website link must reflect the user's choice.
    if (model.provider_id) {
      return _providers.find(pr => pr.id === model.provider_id) || null;
    }
    if (model.api_format) return null;
    return _findProviderByBaseUrl(model.base_url);
  }

  // Stable key used to bucket models by provider for the filter dropdown.
  // Preset providers are keyed by id; unmatched (custom base_url) models
  // share the "custom" bucket.
  function _providerFilterKey(model) {
    const p = _getProvider(model);
    return p ? p.id : "custom";
  }

  function _findProviderByBaseUrl(baseUrl) {
    if (!baseUrl) return null;
    const url = String(baseUrl).trim().replace(/\/+$/, "");
    return _providers.find(p => {
      const candidates = [p.base_url, p.oauth_connection && p.oauth_connection.base_url].concat(
        Array.isArray(p.endpoint_variants) ? p.endpoint_variants.map(v => v.base_url) : []
      ).filter(Boolean);
      return candidates.some(c => {
        const norm = String(c).replace(/\/+$/, "");
        return url === norm || url.startsWith(norm + "/");
      });
    }) || null;
  }

  // Shared resolution for the provider dropdown (edit + duplicate).
  // Priority: the persisted "custom" marker; saved preset provider_id;
  // explicit api_format override (also marks custom — the override dropdown
  // only exists in custom mode, and a base_url reverse lookup must not
  // re-attach a preset here, because preset mode sends api_format:null on
  // save and would silently drop the override); legacy base_url lookup;
  // anthropic_format self-hosted proxy hint.
  function _resolveModalProviderId(model) {
    if (model.provider_id === "custom") return null;
    if (model.provider_id) return model.provider_id;
    if (model.api_format) return null;
    const matched = _findProviderByBaseUrl(model.base_url);
    if (matched) return matched.id;
    return model.anthropic_format ? "anthropic" : null;
  }

  function _renderCard(container, model, index) {
    const isDefault = model.type === "default";
    const isLite    = model.type === "lite";
    // Same resolution rule as _getProvider: saved provider_id wins, an
    // api_format override marks custom, base_url lookup is legacy fallback.
    const provider  = _getProvider(model);
    const providerName = _providerDisplayName(provider);
    const remark = (model.remark || "").trim();
    const websiteUrl   = provider && provider.website_url;
    const displayName = model.model || I18n.t("settings.models.unnamed");

    const card = document.createElement("div");
    card.className = "model-card-grid" + (isDefault ? " model-card-grid-default" : "");
    card.dataset.index = index;

    card.innerHTML = `
      <div class="model-card-grid-info">
        <div class="model-card-grid-head">
          <div class="model-card-grid-head-text">
            <div class="model-card-grid-name-row">
              <span class="model-card-grid-name">${_esc(displayName)}</span>
              ${isDefault ? `<span class="badge badge-default">${I18n.t("settings.models.badge.default")}</span>` : ""}
              ${isLite ? `<span class="badge badge-lite">${I18n.t("settings.models.badge.lite")}</span>` : ""}
            </div>
            <div class="model-card-grid-provider">${_esc(providerName)}</div>
          </div>
          ${!isDefault ? `<button class="btn-card-grid-action btn-card-grid-action-primary" data-index="${index}" data-action="default">
            <svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2l3.09 6.26L22 9.27l-5 4.87 1.18 6.88L12 17.77l-6.18 3.25L7 14.14 2 9.27l6.91-1.01L12 2z"/></svg>
            <span>${I18n.t("settings.models.btn.setDefault")}</span>
          </button>` : ""}
        </div>
        ${model.oauth
          ? `<div class="model-card-grid-model model-card-grid-model-oauth"><svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="11" width="18" height="11" rx="2" ry="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/></svg><span>${I18n.t("settings.models.oauth.badge")}</span></div>`
          : (model.api_key_masked ? `<div class="model-card-grid-model">${_esc(model.api_key_masked)}</div>` : "")}
        ${remark ? `<div class="model-card-grid-remark" title="${_esc(remark)}">
          <span class="model-card-grid-remark-label">${I18n.t("settings.models.field.remark")}</span>
          <span class="model-card-grid-remark-text">${_esc(remark)}</span>
        </div>` : ""}
        <div class="model-card-grid-status">
          <span class="model-test-result" data-index="${index}"></span>
        </div>
      </div>
      <div class="model-card-grid-actions">
        <div class="model-card-grid-toolbar">
          <button class="btn-card-grid-action" data-index="${index}" data-action="test">
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M22 11.08V12a10 10 0 1 1-5.93-9.14"/><polyline points="22 4 12 14.01 9 11.01"/></svg>
            <span>${I18n.t("settings.models.btn.test")}</span>
          </button>
          <button class="btn-card-grid-action" data-index="${index}" data-action="edit">
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M11 4H4a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"/><path d="M18.5 2.5a2.121 2.121 0 0 1 3 3L12 15l-4 1 1-4 9.5-9.5z"/></svg>
            <span>${I18n.t("settings.models.btn.edit")}</span>
          </button>
          <button class="btn-card-grid-action" data-index="${index}" data-action="duplicate">
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="13" height="13" rx="2" ry="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>
            <span>${I18n.t("settings.models.btn.duplicate")}</span>
          </button>
          ${_models.length > 1 ? `<button class="btn-card-grid-action btn-card-grid-action-danger" data-index="${index}" data-action="delete">
            <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="3 6 5 6 21 6"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6m3 0V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/></svg>
            <span>${I18n.t("settings.models.btn.delete")}</span>
          </button>` : ""}
        </div>
      </div>
      <div class="model-card-grid-footer">
        ${websiteUrl ? `<a class="model-card-grid-link" href="${_esc(websiteUrl)}" target="_blank" rel="noopener noreferrer" style="margin-left:auto">
          <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12V7H5a2 2 0 0 1 0-4h14v4"/><path d="M3 5v14a2 2 0 0 0 2 2h16v-5"/><path d="M18 12a2 2 0 0 0 0 4h4v-4Z"/></svg>
          ${I18n.t("settings.models.link.topUp")}
          <svg width="11" height="11" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="M7 17L17 7"/><path d="M8 7h9v9"/></svg>
        </a>` : ""}
      </div>
    `;

    card.querySelector(".model-card-grid-head").prepend(ModelPicker.vendorBadge(displayName));
    container.appendChild(card);
    _bindCompactCardEvents(card, index);
  }

  function _bindCompactCardEvents(card, index) {
    card.querySelectorAll("[data-action]").forEach(btn => {
      btn.addEventListener("click", () => {
        const action = btn.dataset.action;
        switch (action) {
          case "edit":      _openModal(index); break;
          case "test":      _testModel(index); break;
          case "delete":    _removeModel(index); break;
          case "default":   _setAsDefault(index); break;
          case "duplicate": _openModalDuplicate(index); break;
        }
      });
    });
  }

  // ── Modal Functions ────────────────────────────────────────────────────────

  // "Get API Key" link follows the currently resolved provider only; it must
  // be re-synced on every modal open, or it leaks from the previous session.
  function _syncApikeyLink() {
    const link = document.getElementById("model-modal-apikey-link");
    if (!link) return;
    const preset = _modalSelectedProviderId
      ? _providers.find(p => p.id === _modalSelectedProviderId)
      : null;
    if (preset && preset.website_url) {
      link.href = preset.website_url;
      link.style.display = "";
    } else {
      link.removeAttribute("href");
      link.style.display = "none";
    }
  }

  function _openModal(index = -1) {
    const modal = document.getElementById("model-edit-modal");
    const titleEl = document.getElementById("model-modal-title");
    const indexInput = document.getElementById("model-modal-index");

    indexInput.value = index;
    document.getElementById("model-modal-source-id").value = "";
    // Drop any model list fetched for a previously opened model/endpoint.
    _modalRemoteModels = null;
    _noVisionTouched = false;

    // Populate provider dropdown
    _populateModalProviderDropdown();

    if (index >= 0 && _models[index]) {
      // Edit mode
      const model = _models[index];
      titleEl.textContent = I18n.t("settings.models.modal.edit");
      document.getElementById("model-modal-model").value = model.model || "";
      document.getElementById("model-modal-baseurl").value = model.base_url || "";
      document.getElementById("model-modal-apikey").value = model.api_key_masked || "";
      if (_apiFormatSelect) _apiFormatSelect.setValue(model.api_format || "");
      document.getElementById("model-modal-default-field").style.display = "";
      // Lock the checkbox when this is the only configured model: the system
      // must always have one default (backend re-promotes on save), so
      // unchecking would be a silent no-op. Force-checked + disabled makes
      // the constraint visible without any extra copy.
      const setDefaultCb = document.getElementById("model-modal-set-default");
      const isOnlyModel = _models.length === 1;
      setDefaultCb.checked = isOnlyModel ? true : (model.type === "default");
      setDefaultCb.disabled = isOnlyModel;

      // Set provider dropdown value (shared resolution: see
      // _resolveModalProviderId). An api_format override marks custom so the
      // override survives reopen+save instead of being silently dropped.
      const resolvedProviderId = _resolveModalProviderId(model);
      _modalSelectedProviderId = resolvedProviderId;
      _modalProviderIsCustom = !resolvedProviderId;
      // Reopen on the method this row was saved with; defaulting to
      // subscription would hide the key field of a key-based row.
      _modalAuthTab = model.oauth ? "subscription" : "key";
      _syncApiFormatVisibility();
      const resolvedProvider = resolvedProviderId
        ? _providers.find(p => p.id === resolvedProviderId) || null
        : null;
      const providerName = resolvedProvider
        ? _providerDisplayName(resolvedProvider)
        : I18n.t("settings.models.provider.custom");
      const providerValue = document.getElementById("model-modal-provider-value");
      providerValue.textContent = providerName;
      providerValue.classList.remove("placeholder");
      document.getElementById("model-modal-remark").value = model.remark || "";
      const noVision = document.getElementById("model-modal-no-vision");
      noVision.checked = !!(model.capabilities && model.capabilities.vision === false);
      _syncRemarkField();
      _syncApikeyHint();
      _syncApikeyLink();
      _syncOAuthPanel();
    } else {
      // Add mode
      titleEl.textContent = I18n.t("settings.models.modal.add");
      document.getElementById("model-modal-model").value = "";
      document.getElementById("model-modal-baseurl").value = "";
      document.getElementById("model-modal-apikey").value = "";
      document.getElementById("model-modal-remark").value = "";
      document.getElementById("model-modal-no-vision").checked = false;
      if (_apiFormatSelect) _apiFormatSelect.setValue("");
      document.getElementById("model-modal-default-field").style.display = "";
      // Default to checked for new models - most users want their first/new
      // model to take over as the default.
      document.getElementById("model-modal-set-default").checked = true;
      // Reset disabled flag in case the previous open was edit-mode on the
      // sole-model lock path.
      document.getElementById("model-modal-set-default").disabled = false;

      // Reset provider dropdown
      _modalSelectedProviderId = null;
      _modalProviderIsCustom = false;
      _syncApiFormatVisibility();
      _syncRemarkField();
      _syncApikeyHint();
      _syncApikeyLink();
      _syncOAuthPanel();
      const providerValue = document.getElementById("model-modal-provider-value");
      providerValue.textContent = I18n.t("settings.models.placeholder.provider");
      providerValue.classList.add("placeholder");
    }

    // Reset save button
    const saveBtn = document.getElementById("model-modal-save");
    saveBtn.textContent = I18n.t("settings.models.btn.save");
    saveBtn.disabled = false;

    // Clear test result
    document.getElementById("model-modal-test-result").textContent = "";
    document.getElementById("model-modal-test-result").className = "model-test-result";

    _syncPromoHint(document.getElementById("model-modal-promo-hint"));

    modal.style.display = "";
    document.body.style.overflow = "hidden";
    document.getElementById("model-modal-provider-trigger").focus();
  }

  function _closeModal() {
    const modal = document.getElementById("model-edit-modal");
    modal.style.display = "none";
    document.body.style.overflow = "";
    // A half-finished device flow must not keep polling behind a closed modal.
    _oauthReset();
  }

  function _openModalDuplicate(index) {
    const source = _models[index];
    if (!source) return;

    _openModal(-1);

    document.getElementById("model-modal-source-id").value = source.id || "";
    document.getElementById("model-modal-title").textContent = I18n.t("settings.models.modal.duplicate");
    document.getElementById("model-modal-model").value   = source.model    || "";
    document.getElementById("model-modal-baseurl").value = source.base_url || "";
    document.getElementById("model-modal-apikey").value  = source.api_key_masked || "";
    document.getElementById("model-modal-remark").value  = source.remark   || "";
    if (_apiFormatSelect) _apiFormatSelect.setValue(source.api_format || "");

    const resolvedProviderId = _resolveModalProviderId(source);
    _modalSelectedProviderId = resolvedProviderId;
    _modalProviderIsCustom = !resolvedProviderId;
    _modalAuthTab = source.oauth ? "subscription" : "key";
    _syncApiFormatVisibility();
    const providerValue = document.getElementById("model-modal-provider-value");
    const matched = resolvedProviderId
      ? _providers.find(p => p.id === resolvedProviderId) || null
      : null;
    if (matched) {
      providerValue.textContent = matched.name;
      providerValue.classList.remove("placeholder");

      const promoHint = document.getElementById("model-modal-promo-hint");
      if (matched.id !== "openclacky") promoHint.classList.remove("visible");
    } else {
      // Custom / anthropic-format sources previously kept the dropdown stuck
      // on the placeholder; resolve it so the state (and remark field) matches
      // what saving will actually produce.
      const fallback = _modalSelectedProviderId
        ? _providers.find(p => p.id === _modalSelectedProviderId) || null
        : null;
      providerValue.textContent = _providerDisplayName(fallback);
      providerValue.classList.remove("placeholder");
    }
    _syncRemarkField();
    _syncApikeyHint();
    _syncApikeyLink();
    _syncOAuthPanel();
  }

  // API Format only applies to custom providers: preset routing is owned by
  // the backend (provider preset + per-model overrides), and the placeholder
  // state means the user hasn't committed to custom either - so the override
  // dropdown is visible only after an explicit "custom" provider choice.
  function _syncApiFormatVisibility() {
    const field = document.getElementById("model-modal-apiformat-field");
    if (field) field.style.display = _modalProviderIsCustom ? "" : "none";
  }

  function _populateModalProviderDropdown() {
    const dropdown = document.getElementById("model-modal-provider-dropdown");
    // The provider list scrolls on its own while the "Custom" entry sits in
    // a fixed footer area outside the scroll container, so it never scrolls.
    dropdown.innerHTML = `
      <div class="custom-select-list">
        <div class="custom-select-option" data-value="">${I18n.t("settings.models.placeholder.provider")}</div>
        ${_providers.map(p => { const dn = _providerDisplayName(p); return `<div class="custom-select-option" data-value="${p.id}" data-label="${_esc(dn)}">${_esc(dn)}${p.id === "openclacky" ? ` <span class="provider-badge-recommended" data-tooltip-pos="right" data-tooltip-wide data-tooltip="${_esc(I18n.t("provider.recommended.tooltip"))}">${I18n.t("provider.recommended")}</span>` : ""}</div>`; }).join("")}
      </div>
      <div class="custom-select-option custom-select-option-custom" data-value="custom" data-label="${_esc(I18n.t("settings.models.custom"))}">
        <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 20h9"/><path d="M16.5 3.5a2.121 2.121 0 0 1 3 3L7 19l-4 1 1-4L16.5 3.5z"/></svg>
        <span>${I18n.t("settings.models.custom")}</span>
      </div>
    `;
  }

  async function _testModel(index) {
    const model = _models[index];
    if (!model) return;

    const testBtn = document.querySelector(`.btn-test-model[data-index="${index}"]`);
    if (testBtn) testBtn.disabled = true;

    _showTestResult(index, null, "");

    try {
      // A subscription row has no key to send; what can be verified is whether
      // the linked account is still entitled.
      let result;
      if (model.oauth && model.provider_id) {
        const data = await ModelOAuth.probe(model.provider_id);
        const active = data && data.subscription === "active";
        result = {
          ok:      active,
          message: active ? I18n.t("settings.models.oauth.probeOk") : I18n.t("settings.models.oauth.probeNone")
        };
      } else {
        result = await ModelTester.testConnection({
          model:    model.model,
          base_url: model.base_url,
          api_key:  model.api_key_masked,
          id:       model.id,
          index:    typeof model.index === "number" ? model.index : index,
          anthropic_format: model.anthropic_format,
          api_format:       model.api_format
        });
      }
      _showTestResult(index, result.ok, result.message);
    } finally {
      if (testBtn) testBtn.disabled = false;
    }
  }

  async function _saveModalModel() {
    const saveBtn = document.getElementById("model-modal-save");
    const index = parseInt(document.getElementById("model-modal-index").value, 10);

    // A subscription row has no key to test with and its endpoint answers only
    // for entitled accounts — the linked account already proved both. It also
    // owns its endpoint and model alias, so the fields the panel hid are
    // ignored rather than trusted.
    const oauthProvider = _oauthProvider();
    const oauthConn = oauthProvider ? oauthProvider.oauth_connection : null;

    const model = oauthConn
      ? (oauthConn.default_model || "")
      : document.getElementById("model-modal-model").value.trim();
    let base_url = oauthConn
      ? (oauthConn.base_url || "")
      : document.getElementById("model-modal-baseurl").value.trim();
    const api_key = document.getElementById("model-modal-apikey").value.trim();
    // Preset providers own their protocol routing; drop any override so the
    // backend falls back to preset + per-model resolution (overrides are a
    // custom-provider feature).
    const api_format = _modalProviderIsCustom ? ((_apiFormatSelect && _apiFormatSelect.value) || null) : null;

    saveBtn.disabled = true;

    // Anthropic protocol is opted in only when the user picks the Anthropic
    // provider in the modal. Other providers leave the flag absent so the
    // backend's runtime inference (provider preset + model api overrides)
    // decides — preserving e.g. OpenRouter's per-model anthropic-messages
    // routing for Claude sub-models.
    const anthropic_format = oauthConn
      ? oauthConn.api === "anthropic-messages"
      : _modalSelectedProviderId === "anthropic";

    const isNew = index < 0;
    const existing = isNew ? {} : (_models[index] || {});
    const existingId = existing.id || null;
    const sourceId = document.getElementById("model-modal-source-id").value || null;

    if (_oauthSaveBlocked()) {
      saveBtn.textContent = I18n.t("settings.models.btn.save");
      saveBtn.disabled = false;
      _showModalTestResult(false, I18n.t("settings.models.oauth.notConnected"));
      return;
    }

    if (!oauthProvider) {
      saveBtn.textContent = I18n.t("settings.models.btn.testing");
      _showModalTestResult(null, "");

      const result = await ModelTester.testConnection({
        model, base_url, api_key, index, id: existingId || sourceId, anthropic_format, api_format
      });

      if (result.rewrote) {
        base_url = result.base_url;
        const baseInput = document.getElementById("model-modal-baseurl");
        if (baseInput) baseInput.value = base_url;
      }

      _showModalTestResult(result.ok, result.message);

      if (!result.ok) {
        saveBtn.textContent = I18n.t("settings.models.btn.save");
        saveBtn.disabled = false;
        return;
      }
    }

    // Step 2: Save
    saveBtn.textContent = I18n.t("settings.models.btn.saving");

    const hasId = !!existingId;

    // Persist the custom choice as provider_id:"custom" so reopening the
    // modal (and the card badge) stays custom even when base_url matches a
    // preset endpoint; null would fall into the legacy base_url reverse lookup.
    const payload = { model, base_url, anthropic_format, api_format, provider_id: _modalProviderIsCustom ? "custom" : (_modalSelectedProviderId || null) };
    // Stated explicitly: the same provider preset also has a key endpoint, so
    // without this a key-tab row would inherit the subscription marker from
    // the base_url reverse lookup and lose its key field on reopen.
    payload.oauth = !!oauthConn;
    payload.remark = document.getElementById("model-modal-remark").value.trim();
    // Vision override only applies to custom (non-preset) providers — preset
    // capability tables live server-side. The box is only hidden for presets,
    // so its stale state must not leak; {} clears any previously-saved override.
    const noVision = document.getElementById("model-modal-no-vision").checked;
    payload.capabilities = (_modalProviderIsCustom && noVision) ? { vision: false } : {};
    const setDefault = document.getElementById("model-modal-set-default").checked;
    payload.type = setDefault ? "default" : null;
    if (setDefault) {
      _models.forEach((m, i) => {
        if (i !== index && m.type === "default") m.type = null;
      });
    }

    if (api_key && !api_key.includes("****")) {
      payload.api_key = api_key;
    }

    if (!hasId && !payload.api_key && !oauthProvider) {
      if (sourceId) {
        payload.source_id = sourceId;
      } else {
        saveBtn.textContent = I18n.t("settings.models.btn.save");
        saveBtn.disabled = false;
        _showModalTestResult(false, I18n.t("settings.models.placeholder.apikey"));
        return;
      }
    }

    const saveResult = await ModelTester.saveModel(payload, { existingId: hasId ? existingId : null });

    if (saveResult.ok) {
      saveBtn.textContent = I18n.t("settings.models.btn.saved");
      setTimeout(() => {
        _closeModal();
        _load();
        _loadMedia();
      }, 800);
    } else {
      saveBtn.textContent = I18n.t("settings.models.btn.save");
      saveBtn.disabled = false;
      _showModalTestResult(false, saveResult.error || I18n.t("settings.models.saveFailed"));
    }
  }

  function _showModalTestResult(ok, message) {
    const el = document.getElementById("model-modal-test-result");
    if (!el) return;
    if (ok === null) { el.textContent = I18n.t("settings.models.btn.testing"); el.className = "model-test-result result-testing"; return; }
    el.textContent = ok ? `✓ ${message || I18n.t("settings.models.connected")}` : `✗ ${I18n.t("settings.models.testFail")}: ${message || I18n.t("settings.models.failed")}`;
    el.className = `model-test-result ${ok ? "result-ok" : "result-fail"}`;
  }

  function _positionDropdownFixed(dropdown, anchor) {
    // Set the width before measuring: a narrower panel wraps more and needs
    // more vertical room.
    dropdown.style.width = anchor.getBoundingClientRect().width + "px";
    FloatingDropdown.place(dropdown, anchor);
  }

  function _resetDropdownPosition(dropdown) {
    FloatingDropdown.reset(dropdown);
  }

  function _openProviderDropdown() {
    if (_providerSelect) _providerSelect.open();
  }

  function _closeProviderDropdown() {
    if (_providerSelect) _providerSelect.close();
  }

  function _initModal() {
    // Close button
    document.getElementById("model-modal-close").addEventListener("click", _closeModal);
    document.getElementById("model-modal-cancel").addEventListener("click", _closeModal);

    // Save button
    document.getElementById("model-modal-save").addEventListener("click", _saveModalModel);

    // Auth-method tabs (subscription login vs API key) for providers that
    // offer both.
    const authTabs = document.getElementById("model-modal-auth-tabs");
    if (authTabs) {
      authTabs.addEventListener("click", (e) => {
        const btn = e.target.closest("[data-auth-tab]");
        if (btn) _setAuthTab(btn.dataset.authTab);
      });
    }

    // ESC to close
    document.addEventListener("keydown", (e) => {
      if (e.key === "Escape" && document.getElementById("model-edit-modal").style.display !== "none") {
        _closeModal();
      }
    });

    // Provider dropdown toggle (fixed-positioned like the model/base-url dropdowns)
    _providerSelect = CustomSelect.init({
      trigger: document.getElementById("model-modal-provider-trigger"),
      dropdown: document.getElementById("model-modal-provider-dropdown"),
      anchor: document.getElementById("model-modal-provider-wrapper"),
      portal: true,
      onSelect: function (value) {
        // Track the picked provider so test/save can flag anthropic_format=true
        // when the user explicitly picks Anthropic. Empty / "custom" → null.
        _modalSelectedProviderId = (value && value !== "custom") ? value : null;
        _modalProviderIsCustom = value === "custom";

        const preset = _modalSelectedProviderId
          ? _providers.find(p => p.id === _modalSelectedProviderId) || null
          : null;

        // A provider that offers a subscription login opens on that tab: it is
        // the lighter path and the reason the provider is listed at all. The
        // endpoint/model fields are filled from whichever tab is active, so the
        // tab must be settled before anything reads them. A flow left pending
        // for the previous provider can never complete against this one, so it
        // is dropped here rather than polling until it expires.
        _oauthReset();
        _modalAuthTab = "subscription";
        if (preset) {
          _applyAuthTabValues(preset);
        } else {
          // "custom" (or the placeholder) abandons the preset: clear leftover
          // model/base_url so stale values never survive.
          document.getElementById("model-modal-model").value = "";
          document.getElementById("model-modal-baseurl").value = "";
          setTimeout(() => _updateModalModelDropdown(), 0);
        }

        _syncApiFormatVisibility();
        _syncRemarkField();
        _syncApikeyHint();
        _syncApikeyLink();
        _syncOAuthPanel();

        // Show/hide promo hint
        _syncPromoHint(document.getElementById("model-modal-promo-hint"));
      }
    });

    const apiFormatSelect = CustomSelect.init({
      trigger: document.getElementById("model-modal-api-format-trigger"),
      dropdown: document.getElementById("model-modal-api-format-dropdown"),
      anchor: document.getElementById("model-modal-api-format-wrapper"),
      portal: true
    });
    _apiFormatSelect = apiFormatSelect;

    // Toggle API key visibility
    document.getElementById("model-modal-toggle-key").addEventListener("click", () => {
      const input   = document.getElementById("model-modal-apikey");
      const eyeSvg  = document.getElementById("model-modal-toggle-key").querySelector("svg");
      const isPassword = input.type === "password";
      input.type = isPassword ? "text" : "password";
      // Switch icon: eye-off ↔ eye
      eyeSvg.innerHTML = isPassword
        ? `<path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M15 12a3 3 0 11-6 0 3 3 0 016 0z"></path><path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M2.458 12C3.732 7.943 7.523 5 12 5c4.478 0 8.268 2.943 9.542 7-1.274 4.057-5.064 7-9.542 7-4.477 0-8.268-2.943-9.542-7z"></path>`
        : `<path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M13.875 18.825A10.05 10.05 0 0112 19c-4.478 0-8.268-2.943-9.543-7a9.97 9.97 0 011.563-3.029m5.858.908a3 3 0 114.243 4.243M9.878 9.878l4.242 4.242M9.88 9.88l-3.29-3.29m7.532 7.532l3.29 3.29M3 3l3.59 3.59m0 0A9.953 9.953 0 0112 5c4.478 0 8.268 2.943 9.543 7a10.025 10.025 0 01-4.132 5.411m0 0L21 21"></path>`;
    });

    // Model dropdown functionality
    const modelDropdownBtn = document.getElementById("model-modal-model-dropdown-btn");
    const modelDropdown = document.getElementById("model-modal-model-dropdown");
    const modelCombobox = document.getElementById("model-modal-model-combobox");
    const modelInput = document.getElementById("model-modal-model");

    function _openModelDropdown() {
      _closeBaseUrlDropdown();
      _closeProviderDropdown();
      _updateModalModelDropdown();
      modelDropdown.style.display = "block";
      document.body.appendChild(modelDropdown);
      // Measure only after the panel is in the document, otherwise
      // scrollHeight is 0 and the flip-up decision is blind.
      _positionDropdownFixed(modelDropdown, modelCombobox);
      // Opening the dropdown is an explicit "show me what this endpoint
      // offers" intent — fetch when there is no fresh list yet. Masked keys
      // are allowed on this trigger only: the server resolves them from the
      // stored config, so editing a saved custom model can still list it.
      _loadRemoteModels({ allowMasked: true });
    }

    function _closeModelDropdown() {
      modelDropdown.style.display = "none";
      _resetDropdownPosition(modelDropdown);
      modelCombobox.appendChild(modelDropdown);
    }

    modelDropdownBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      if (modelDropdown.style.display === "block") {
        _closeModelDropdown();
      } else {
        _openModelDropdown();
      }
    });

    // Base URL dropdown functionality
    const baseUrlDropdownBtn = document.getElementById("model-modal-baseurl-dropdown-btn");
    const baseUrlDropdown = document.getElementById("model-modal-baseurl-dropdown");
    const baseUrlCombobox = document.getElementById("model-modal-baseurl-combobox");
    const baseUrlInput = document.getElementById("model-modal-baseurl");

    function _openBaseUrlDropdown() {
      _closeModelDropdown();
      _closeProviderDropdown();
      _updateModalBaseUrlDropdown();
      baseUrlDropdown.style.display = "block";
      document.body.appendChild(baseUrlDropdown);
      _positionDropdownFixed(baseUrlDropdown, baseUrlCombobox);
    }

    function _closeBaseUrlDropdown() {
      baseUrlDropdown.style.display = "none";
      _resetDropdownPosition(baseUrlDropdown);
      baseUrlCombobox.appendChild(baseUrlDropdown);
    }

    baseUrlDropdownBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      if (baseUrlDropdown.style.display === "block") {
        _closeBaseUrlDropdown();
      } else {
        _openBaseUrlDropdown();
      }
    });

    // Update model dropdown when base_url changes, and refresh the fetched
    // list for the new endpoint (skipped for presets/masked keys — see
    // _shouldFetchRemoteModels).
    baseUrlInput.addEventListener("blur", () => {
      _updateModalModelDropdown();
      _loadRemoteModels();
    });

    // Finishing the API key is the moment a custom endpoint becomes listable:
    // fetch its models in the background so the dropdown is already populated
    // when the user opens it.
    document.getElementById("model-modal-apikey").addEventListener("blur", () => {
      _loadRemoteModels();
    });

    document.getElementById("model-modal-apikey").addEventListener("input", _syncApikeyHint);
    modelInput.addEventListener("change", _syncNoVisionFromModel);
    // pointerdown fires before the model input blurs, so a click straight from
    // the model field onto the box is not overridden by the change handler.
    const noVisionField = document.getElementById("model-modal-no-vision-field");
    noVisionField.addEventListener("pointerdown", () => { _noVisionTouched = true; });
    document.getElementById("model-modal-no-vision").addEventListener("change", () => {
      _noVisionTouched = true;
    });

    // Close dropdowns on outside click
    document.addEventListener("mousedown", (e) => {
      if (!modelCombobox.contains(e.target) && !modelDropdown.contains(e.target)) {
        _closeModelDropdown();
      }
      if (!baseUrlCombobox.contains(e.target) && !baseUrlDropdown.contains(e.target)) {
        _closeBaseUrlDropdown();
      }
    });
  }

  function _getModalCurrentProvider() {
    const baseUrlInput = document.getElementById("model-modal-baseurl");
    const url = (baseUrlInput?.value || "").trim().replace(/\/+$/, "");
    if (!url) return null;
    return _providers.find(p => {
      const candidates = [p.base_url, p.oauth_connection && p.oauth_connection.base_url].concat(
        Array.isArray(p.endpoint_variants) ? p.endpoint_variants.map(v => v.base_url) : []
      ).filter(Boolean);
      return candidates.some(c => {
        const norm = String(c).replace(/\/+$/, "");
        return url === norm || url.startsWith(norm + "/");
      });
    }) || null;
  }

  function _updateModalModelDropdown() {
    const modelDropdown = document.getElementById("model-modal-model-dropdown");
    const modelInput = document.getElementById("model-modal-model");
    const provider = _getModalCurrentProvider();
    const picked = _modalDropdownModels(provider);

    if (picked.models.length === 0) {
      modelDropdown.innerHTML = `<div class="model-dropdown-empty">${I18n.t("settings.models.noModels") || "No preset models available"}</div>`;
      return;
    }

    const status = picked.remote
      ? `<div class="model-dropdown-status">${I18n.t("settings.models.fetchedFrom", { endpoint: _esc(picked.endpoint), count: picked.models.length })}</div>`
      : "";

    modelDropdown.innerHTML = status;
    picked.models.forEach(m => {
      const opt = document.createElement("div");
      opt.className = "model-dropdown-option";
      opt.dataset.value = m;
      opt.appendChild(ModelPicker.vendorBadge(m));
      const label = document.createElement("span");
      label.className = "model-dropdown-option-label";
      label.textContent = m;
      opt.appendChild(label);

      // Price ratio and the "auto" hint come from the shared ModelPicker
      // logic, so this list matches the in-session model lists.
      const right = document.createElement("span");
      right.className = "model-dropdown-option-right";
      opt.appendChild(right);
      ModelPicker.decorateModelRow(opt, m, right);

      modelDropdown.appendChild(opt);
    });

    modelDropdown.querySelectorAll(".model-dropdown-option").forEach(opt => {
      opt.addEventListener("click", (e) => {
        e.stopPropagation();
        modelInput.value = opt.dataset.value;
        _syncNoVisionFromModel();
        modelDropdown.style.display = "none";
      });
    });
  }

  // Which model ids the dropdown should offer: the list fetched from the
  // endpoint the user typed wins, but only while that exact base_url+api_key
  // pair is still in the form. Otherwise fall back to the matched provider's
  // preset models.
  // Model list for the dropdown. A subscription row talks to the provider's
  // subscription endpoint, which serves its own (small) model set — offering
  // the pay-per-token aliases there would list models the key cannot reach.
  function _modalDropdownModels(provider) {
    const subModels = _modalAuthTab === "subscription" && provider?.oauth_connection
      ? provider.oauth_connection.models
      : null;
    if (subModels) {
      return { models: subModels, remote: false, endpoint: "" };
    }
    const baseUrl = (document.getElementById("model-modal-baseurl")?.value || "").trim();
    const apiKey = (document.getElementById("model-modal-apikey")?.value || "").trim();
    const fresh = _modalRemoteModels && _modalRemoteModels.key === _remoteModelsKey(baseUrl, apiKey);
    return fresh
      ? { models: _modalRemoteModels.models, remote: true, endpoint: _prettyEndpoint(baseUrl) }
      : { models: provider?.models || [], remote: false, endpoint: "" };
  }

  // Cache identity for a fetched list — editing Base URL or API Key should not
  // keep offering models that were listed for the previous pair.
  function _remoteModelsKey(baseUrl, apiKey) {
    return baseUrl + "\u0000" + apiKey;
  }

  // "https://llm.example.com/v1/" → "llm.example.com/v1" for the status row.
  function _prettyEndpoint(rawUrl) {
    const trimmed = String(rawUrl || "").trim();
    try {
      const parsed = new URL(trimmed);
      return (parsed.host + parsed.pathname).replace(/\/+$/, "");
    } catch (e) {
      return trimmed.replace(/^https?:\/\//, "").replace(/\/+$/, "");
    }
  }

  function _modalApiFormat() {
    return _modalProviderIsCustom ? ((_apiFormatSelect && _apiFormatSelect.value) || null) : null;
  }

  // Decide whether a trigger (API-key blur, Base-URL blur, dropdown open)
  // should fetch the endpoint's model list. Shared by all triggers so they
  // cannot double-fire or race each other.
  //
  // `allowMasked` is true only for the dropdown-open trigger: there the user
  // explicitly asked for a list, and the server resolves a masked key back to
  // the stored secret via the model id/index. Blur-triggered fetches skip
  // masked keys (upstream guidance) so merely opening a model for editing
  // never fires a request at the provider.
  function _shouldFetchRemoteModels({ allowMasked }) {
    if (_remoteLoadInFlight) return false;
    const baseUrl = (document.getElementById("model-modal-baseurl")?.value || "").trim();
    const apiKey = (document.getElementById("model-modal-apikey")?.value || "").trim();
    if (!baseUrl || !apiKey) return false;
    if (!allowMasked && apiKey.includes("****")) return false;
    // Preset providers keep their static model list (upstream guidance).
    if (_getModalCurrentProvider()) return false;
    // Same pair already fetched — reuse the cache.
    if (_modalRemoteModels && _modalRemoteModels.key === _remoteModelsKey(baseUrl, apiKey)) {
      return false;
    }
    return true;
  }

  // Query the typed endpoint for the model ids it advertises and offer them in
  // the Model dropdown. Triggered automatically, never by a dedicated button.
  async function _loadRemoteModels({ allowMasked = false } = {}) {
    if (!_shouldFetchRemoteModels({ allowMasked })) return;

    const dropdown = document.getElementById("model-modal-model-dropdown");
    const baseUrl = (document.getElementById("model-modal-baseurl")?.value || "").trim();
    const apiKey = (document.getElementById("model-modal-apikey")?.value || "").trim();
    const index = parseInt(document.getElementById("model-modal-index").value, 10);
    const sourceId = document.getElementById("model-modal-source-id").value || null;
    const existing = index >= 0 ? (_models[index] || {}) : {};

    // Paint progress/errors only while the dropdown is open, checked live at
    // paint time: a blur-triggered fetch runs in the background, and the user
    // may open the dropdown while it is still in flight — the outcome (error,
    // empty, loading) is exactly what they are waiting for then. Failures and
    // empty results are deliberately not cached, so reopening retries.
    function _paint(text) {
      if (dropdown.style.display !== "block") return;
      dropdown.innerHTML = `<div class="model-dropdown-empty">${text}</div>`;
    }

    _remoteLoadInFlight = true;
    let result;
    try {
      _paint(I18n.t("settings.models.loadingModels") || "Loading models…");
      result = await ModelTester.listModels({
        base_url: baseUrl,
        api_key: apiKey,
        api_format: _modalApiFormat(),
        id: existing.id || sourceId,
        index: index >= 0 ? index : undefined
      });
    } catch (e) {
      result = { ok: false, message: e.message };
    }
    _remoteLoadInFlight = false;

    if (!result.ok) {
      _paint(I18n.t("settings.models.loadFailed", { msg: _esc(result.message || "") })
        || "Couldn't load models");
      return;
    }

    if (result.models.length === 0) {
      _paint(I18n.t("settings.models.loadEmpty") || "Endpoint returned no models");
      return;
    }

    _modalRemoteModels = { key: _remoteModelsKey(baseUrl, apiKey), models: result.models };
    _updateModalModelDropdown();
  }

  function _updateModalBaseUrlDropdown() {
    const baseUrlDropdown = document.getElementById("model-modal-baseurl-dropdown");
    const baseUrlInput = document.getElementById("model-modal-baseurl");
    const provider = _getModalCurrentProvider();
    const variants = provider && Array.isArray(provider.endpoint_variants) ? provider.endpoint_variants : [];

    if (variants.length === 0) {
      baseUrlDropdown.innerHTML = `<div class="model-dropdown-empty">${I18n.t("settings.models.baseurl.noVariants")}</div>`;
      return;
    }

    baseUrlDropdown.innerHTML = variants.map(v => {
      const translated = v.label_key ? I18n.t(v.label_key) : null;
      const labelText = (translated && translated !== v.label_key) ? translated : (v.label || v.base_url);
      const label = _esc(labelText);
      const url = _esc(v.base_url);
      return `
        <div class="model-dropdown-option base-url-dropdown-option" data-value="${url}">
          <div class="base-url-dropdown-label">${label}</div>
          <div class="base-url-dropdown-url">${url}</div>
        </div>`;
    }).join("");

    baseUrlDropdown.querySelectorAll(".base-url-dropdown-option").forEach(opt => {
      opt.addEventListener("click", (e) => {
        e.stopPropagation();
        baseUrlInput.value = opt.dataset.value;
        baseUrlDropdown.style.display = "none";
        _updateModalModelDropdown();
      });
    });
  }

  // The OpenClacky AI Keys ad appears twice (model modal + Secondary Models).
  // It's the same campaign, so one dismissal silences both — nobody wants to
  // hunt down a banner twice.
  // The OpenClacky AI Keys ad lives on two surfaces (the Secondary Models banner
  // and the model editor hint). Each keeps its own dismissal flag, so closing one
  // never silences the other.
  const AI_KEYS_PROMO_DISMISSED_KEY = "clacky-ai-keys-promo-dismissed";
  const MODEL_MODAL_PROMO_DISMISSED_KEY = "clacky-model-modal-promo-dismissed";

  function _promoDismissed(key) {
    try { return localStorage.getItem(key) === "1"; } catch (_) { return false; }
  }

  function _aiKeysPromoDismissed() { return _promoDismissed(AI_KEYS_PROMO_DISMISSED_KEY); }

  function _dismissAiKeysPromo() {
    try { localStorage.setItem(AI_KEYS_PROMO_DISMISSED_KEY, "1"); } catch (_) {}
    _updateMediaPromo();
  }

  function _modelModalPromoDismissed() { return _promoDismissed(MODEL_MODAL_PROMO_DISMISSED_KEY); }

  function _dismissModelModalPromo() {
    try { localStorage.setItem(MODEL_MODAL_PROMO_DISMISSED_KEY, "1"); } catch (_) {}
    _syncPromoHint(document.getElementById("model-modal-promo-hint"));
  }

  // The OpenClacky AI Keys promo only makes sense while the provider is still
  // unpicked (add flow) or is OpenClacky itself; editing e.g. a DeepSeek model
  // has nothing to gain from it.
  function _shouldShowPromo(providerId, isCustom) {
    if (_modelModalPromoDismissed()) return false;
    if (isCustom) return false;
    return !providerId || providerId === "openclacky";
  }

  function _syncPromoHint(promoHint) {
    if (!promoHint) return;
    if (_shouldShowPromo(_modalSelectedProviderId, _modalProviderIsCustom)) {
      _showPromoHint(promoHint);
    } else {
      promoHint.classList.remove("visible");
    }
  }

  function _showPromoHint(promoHint) {
    const items = [
      I18n.t("provider.promo.openclacky.1"),
      I18n.t("provider.promo.openclacky.2"),
      I18n.t("provider.promo.openclacky.3"),
    ];
    const title = `<div class="promo-head"><span class="promo-title">${I18n.t("provider.promo.openclacky.title")}</span></div>`;
    const body = items.map(s => `<div class="promo-item"><span class="promo-dot" aria-hidden="true"></span><span>${s}</span></div>`).join("");
    const dismissLabel = _esc(I18n.t("settings.promo.dismiss"));
    const close = `<button type="button" class="promo-close" aria-label="${dismissLabel}" title="${dismissLabel}"><svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.25" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg></button>`;
    promoHint.innerHTML = `<div class="promo-inner">${title}${body}</div>`;
    promoHint.querySelector(".promo-head").insertAdjacentHTML("beforeend", `<span class="promo-actions">${close}</span>`);
    promoHint.querySelector(".promo-close").addEventListener("click", _dismissModelModalPromo);
    promoHint.classList.add("visible");
  }

  function _bindCardEvents(card, index) {
    const customSelectWrapper = card.querySelector(".custom-select-wrapper");
    const trigger = customSelectWrapper.querySelector(".custom-select-trigger");
    const dropdown = customSelectWrapper.querySelector(".custom-select-dropdown");

    // Initialize promo hint: only show for new cards (no existing model config)
    const quickSetupField = card.querySelector(".quick-setup-field");
    const isNewCard = quickSetupField && quickSetupField.style.display !== "none";
    const initialPromoHint = card.querySelector(`.provider-promo-hint[data-index="${index}"]`);
    const initialSelected = dropdown.querySelector(".custom-select-option.selected");
    const initialValue = initialSelected ? initialSelected.dataset.value : "";
    if (isNewCard && initialPromoHint && (!initialValue || initialValue === "openclacky")) {
      _showPromoHint(initialPromoHint);
    }

    CustomSelect.init({
      trigger: trigger,
      dropdown: dropdown,
      onSelect: function (value) {
        // Auto-fill model & base_url if a provider preset was selected
        const getApiKeyLink = card.querySelector(`.get-apikey-link[data-index="${index}"]`);
        const promoHint = card.querySelector(`.provider-promo-hint[data-index="${index}"]`);
        if (value && value !== "custom") {
          const preset = _providers.find(p => p.id === value);
          if (preset) {
            const modelInput   = card.querySelector(`[data-key="model"]`);
            const baseUrlInput = card.querySelector(`[data-key="base_url"]`);
            if (modelInput)   modelInput.value   = preset.default_model || "";
            if (baseUrlInput) baseUrlInput.value = preset.base_url       || "";
            // Show "how to get" link if provider has a website_url
            if (getApiKeyLink && preset.website_url) {
              getApiKeyLink.href = preset.website_url;
              getApiKeyLink.style.display = "";
            } else if (getApiKeyLink) {
              getApiKeyLink.style.display = "none";
            }
          }
          // Show promo hint for openclacky, hide for others
          if (promoHint) {
            if (value === "openclacky") {
              _showPromoHint(promoHint);
            } else {
              promoHint.classList.remove("visible");
            }
          }
        } else {
          if (getApiKeyLink) getApiKeyLink.style.display = "none";
          // Show promo hint when no provider selected (default state)
          if (promoHint) _showPromoHint(promoHint);
        }
      }
    });

    // Toggle API key visibility
    const toggleKeyBtn = card.querySelector(".btn-toggle-key");
    const apiKeyInput = card.querySelector(".api-key-input");
    const eyeIcon = toggleKeyBtn.querySelector("svg");
    
    toggleKeyBtn.addEventListener("click", () => {
      const isPassword = apiKeyInput.type === "password";
      apiKeyInput.type = isPassword ? "text" : "password";
      
      // Update icon
      if (isPassword) {
        // Show eye-off icon
        eyeIcon.innerHTML = `
          <path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M13.875 18.825A10.05 10.05 0 0112 19c-4.478 0-8.268-2.943-9.543-7a9.97 9.97 0 011.563-3.029m5.858.908a3 3 0 114.243 4.243M9.878 9.878l4.242 4.242M9.88 9.88l-3.29-3.29m7.532 7.532l3.29 3.29M3 3l3.59 3.59m0 0A9.953 9.953 0 0112 5c4.478 0 8.268 2.943 9.543 7a10.025 10.025 0 01-4.132 5.411m0 0L21 21"></path>
        `;
      } else {
        // Show eye icon
        eyeIcon.innerHTML = `
          <path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M15 12a3 3 0 11-6 0 3 3 0 016 0z"></path>
          <path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M2.458 12C3.732 7.943 7.523 5 12 5c4.478 0 8.268 2.943 9.542 7-1.274 4.057-5.064 7-9.542 7-4.477 0-8.268-2.943-9.542-7z"></path>
        `;
      }
    });

    // Save: auto-test first, then save if passed
    card.querySelector(".btn-save-model").addEventListener("click", () => _saveModel(index));

    // Remove model
    const removeBtn = card.querySelector(".btn-model-remove");
    if (removeBtn) {
      removeBtn.addEventListener("click", () => _removeModel(index));
    }

    // Set as default model
    const setDefaultBtn = card.querySelector(".btn-set-default");
    if (setDefaultBtn) {
      setDefaultBtn.addEventListener("click", () => _setAsDefault(index));
    }

    // Model name combobox: dropdown button + model list
    const modelCombobox = card.querySelector(".model-name-combobox");
    const modelInput = modelCombobox.querySelector(".model-name-input");
    const modelDropdownBtn = modelCombobox.querySelector(".model-name-dropdown-btn");
    const modelDropdown = modelCombobox.querySelector(".model-name-dropdown");

    // Build model list from current base_url's provider
    const _updateModelDropdown = () => {
      const baseUrlInput = card.querySelector(`[data-key="base_url"]`);
      const baseUrl = baseUrlInput ? baseUrlInput.value.trim().replace(/\/+$/, "") : "";

      // Find provider by matching base_url against BOTH the canonical
      // preset.base_url AND every endpoint_variants[].base_url — otherwise
      // picking e.g. GLM's Coding-Plan variant would wipe the model list
      // because only the canonical URL would match.
      const provider = _providers.find(p => {
        const candidates = [p.base_url, p.oauth_connection && p.oauth_connection.base_url].concat(
          Array.isArray(p.endpoint_variants) ? p.endpoint_variants.map(v => v.base_url) : []
        ).filter(Boolean);
        return candidates.some(c => {
          const norm = String(c).replace(/\/+$/, "");
          return baseUrl === norm || baseUrl.startsWith(norm + "/");
        });
      });
      const models = provider?.models || [];

      if (models.length === 0) {
        modelDropdown.innerHTML = '<div class="model-dropdown-empty">No preset models available</div>';
        return;
      }

      // Render model options
      modelDropdown.innerHTML = models.map(m => 
        `<div class="model-dropdown-option" data-value="${_esc(m)}">${_esc(m)}</div>`
      ).join("");

      // Bind click events
      modelDropdown.querySelectorAll(".model-dropdown-option").forEach(opt => {
        opt.addEventListener("click", (e) => {
          e.stopPropagation();
          const value = opt.dataset.value;
          if (modelInput) modelInput.value = value;
          modelDropdown.style.display = "none";
        });
      });
    };

    // Toggle dropdown
    modelDropdownBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const isOpen = modelDropdown.style.display === "block";
      
      // Close all other model dropdowns
      document.querySelectorAll(".model-name-dropdown").forEach(d => {
        d.style.display = "none";
      });

      if (!isOpen) {
        _updateModelDropdown();
        modelDropdown.style.display = "block";
      }
    });

    // Close dropdown when clicking outside
    document.addEventListener("click", () => {
      modelDropdown.style.display = "none";
    });

    // Re-populate model list when base_url changes
    const baseUrlInput = card.querySelector(`[data-key="base_url"]`);
    if (baseUrlInput) {
      baseUrlInput.addEventListener("blur", () => {
        _updateModelDropdown();
      });
    }

    // Base URL combobox: dropdown button + endpoint_variants list.
    //
    // Rationale: some providers (GLM on Zhipu/Z.ai, MiniMax on .com/.io) run
    // multiple regional / billing-plan endpoints under a single identity.
    // Listing every variant lets the user pick the right one instead of
    // hand-editing the URL, while still allowing free-form input for
    // unknown / self-hosted proxies. Mirrors the model-name combobox.
    //
    // Data source: the endpoint_variants[] field on each provider preset,
    // resolved by matching the currently-entered base_url against every
    // preset's {base_url + endpoint_variants[].base_url}. When no variants
    // are declared for the matched provider (single-endpoint providers like
    // Anthropic, OpenClacky), the dropdown shows an "empty" hint.
    const baseUrlCombobox   = card.querySelector(".base-url-combobox");
    const baseUrlDropdownBtn = baseUrlCombobox.querySelector(".base-url-dropdown-btn");
    const baseUrlDropdown   = baseUrlCombobox.querySelector(".base-url-dropdown");

    // Resolve the "active" provider preset from the current form values:
    // 1. If the Quick Setup select points at a known provider, use that
    //    (even before the base_url input is typed into).
    // 2. Otherwise fall back to matching the current base_url against all
    //    preset base_url + endpoint_variants. Unknown URLs → null.
    const _currentProvider = () => {
      const selected = card.querySelector(".custom-select-option.selected");
      const selectedId = selected?.dataset.value;
      if (selectedId && selectedId !== "custom") {
        const byId = _providers.find(p => p.id === selectedId);
        if (byId) return byId;
      }
      const url = (baseUrlInput?.value || "").trim().replace(/\/+$/, "");
      if (!url) return null;
      return _providers.find(p => {
        const candidates = [p.base_url, p.oauth_connection && p.oauth_connection.base_url].concat(
          Array.isArray(p.endpoint_variants) ? p.endpoint_variants.map(v => v.base_url) : []
        ).filter(Boolean);
        return candidates.some(c => {
          const norm = String(c).replace(/\/+$/, "");
          return url === norm || url.startsWith(norm + "/");
        });
      }) || null;
    };

    const _renderBaseUrlDropdown = () => {
      const provider = _currentProvider();
      const variants = provider && Array.isArray(provider.endpoint_variants)
        ? provider.endpoint_variants
        : [];

      if (variants.length === 0) {
        baseUrlDropdown.innerHTML =
          `<div class="model-dropdown-empty">${I18n.t("settings.models.baseurl.noVariants")}</div>`;
        return;
      }

      baseUrlDropdown.innerHTML = variants.map(v => {
        // Prefer i18n key (localised per UI language); fall back to literal
        // `label` (shipped English copy) and finally to base_url for safety.
        // Pattern: _translateVariant(v) -> "大陆 · 按量付费" in zh, "Mainland · Pay-as-you-go" in en.
        const translated = v.label_key ? I18n.t(v.label_key) : null;
        // I18n.t typically returns the key itself when missing — treat that as a miss.
        const labelText = (translated && translated !== v.label_key) ? translated : (v.label || v.base_url);
        const label = _esc(labelText);
        const url   = _esc(v.base_url);
        return `
          <div class="model-dropdown-option base-url-dropdown-option" data-value="${url}">
            <div class="base-url-dropdown-label">${label}</div>
            <div class="base-url-dropdown-url">${url}</div>
          </div>`;
      }).join("");

      baseUrlDropdown.querySelectorAll(".base-url-dropdown-option").forEach(opt => {
        opt.addEventListener("click", (e) => {
          e.stopPropagation();
          if (baseUrlInput) {
            baseUrlInput.value = opt.dataset.value;
            // Trigger model-list refresh since base_url just changed.
            _updateModelDropdown();
          }
          baseUrlDropdown.style.display = "none";
        });
      });
    };

    baseUrlDropdownBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const isOpen = baseUrlDropdown.style.display === "block";
      // Close sibling dropdowns (model-name + other base-url) to avoid overlap.
      document.querySelectorAll(".model-name-dropdown, .base-url-dropdown").forEach(d => {
        d.style.display = "none";
      });
      if (!isOpen) {
        _renderBaseUrlDropdown();
        baseUrlDropdown.style.display = "block";
      }
    });

    // Close dropdown when clicking outside
    document.addEventListener("click", () => {
      baseUrlDropdown.style.display = "none";
    });
  }

  // ── Read form values from a card ────────────────────────────────────────────

  function _readCard(index) {
    const card = document.querySelector(`.model-card[data-index="${index}"]`);
    if (!card) return null;
    return {
      index,
      model:            card.querySelector(`[data-key="model"]`).value.trim(),
      base_url:         card.querySelector(`[data-key="base_url"]`).value.trim(),
      api_key:          card.querySelector(`[data-key="api_key"]`).value.trim(),
      // The inline card form has no provider picker — preserve whatever the
      // model was saved with. The modal flow is the only place where the
      // user can flip this flag.
      anthropic_format: !!_models[index]?.anthropic_format,
      type:             _models[index]?.type ?? null
    };
  }

  // ── Save ─────────────────────────────────────────────────────────────────────

  async function _saveModel(index) {
    const saveBtn = document.querySelector(`.btn-save-model[data-index="${index}"]`);
    const updated = _readCard(index);
    if (!updated) return;

    saveBtn.disabled = true;

    // Step 1: auto-test first
    saveBtn.textContent = I18n.t("settings.models.btn.testing");
    _showTestResult(index, null, "");

    try {
      const testRes = await fetch("/api/config/test", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ...updated, index })
      });
      const testData = await testRes.json();
      _showTestResult(index, testData.ok, testData.message);

      if (!testData.ok) {
        // Test failed — stop, let user fix
        saveBtn.textContent = I18n.t("settings.models.btn.save");
        saveBtn.disabled = false;
        return;
      }
    } catch (e) {
      _showTestResult(index, false, e.message);
      saveBtn.textContent = I18n.t("settings.models.btn.save");
      saveBtn.disabled = false;
      return;
    }

    // Step 2: test passed — now save via single-item endpoint.
    //
    // Contract (see http_server.rb):
    //   - Row has an id already → PATCH /api/config/models/:id
    //   - No id yet (locally-added row) → POST /api/config/models to
    //     create, then capture the server-assigned id.
    // We NEVER send "the whole list" — each save touches exactly one row,
    // so no bug in this function can ever affect another model's api_key.
    saveBtn.textContent = I18n.t("settings.models.btn.saving");

    const existing = _models[index] || {};
    const hasId    = !!existing.id;

    // For PATCH: only send api_key if the user actually typed something
    // non-masked. The masked display value ("sk-ab12****...5678") must
    // never be sent as api_key — the server treats it as "no change"
    // defensively, but the cleanest path is simply to omit it.
    const payload = {
      model:            updated.model,
      base_url:         updated.base_url,
      anthropic_format: updated.anthropic_format,
      type:             updated.type
    };
    if (updated.api_key && !updated.api_key.includes("****")) {
      payload.api_key = updated.api_key;
    }

    try {
      let res, data;
      if (hasId) {
        res  = await fetch(`/api/config/models/${encodeURIComponent(existing.id)}`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(payload)
        });
        data = await res.json();
      } else {
        // Creation requires a non-empty api_key — surface a friendly
        // error rather than a server 422.
        if (!payload.api_key) {
          saveBtn.textContent = I18n.t("settings.models.btn.save");
          saveBtn.disabled    = false;
          _showTestResult(index, false, I18n.t("settings.models.placeholder.apikey"));
          return;
        }
        res  = await fetch(`/api/config/models`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(payload)
        });
        data = await res.json();
        if (data.ok && data.id) {
          // Record the assigned id so subsequent saves become PATCH.
          _models[index].id = data.id;
        }
      }

      if (data.ok) {
        saveBtn.textContent = I18n.t("settings.models.btn.saved");
        setTimeout(() => { saveBtn.textContent = I18n.t("settings.models.btn.save"); saveBtn.disabled = false; }, 1500);
        // Reload to get fresh masked keys
        setTimeout(_load, 1600);
      } else {
        saveBtn.textContent = I18n.t("settings.models.btn.save");
        saveBtn.disabled = false;
        _showTestResult(index, false, data.error || I18n.t("settings.models.saveFailed"));
      }
    } catch (e) {
      saveBtn.textContent = I18n.t("settings.models.btn.save");
      saveBtn.disabled = false;
      _showTestResult(index, false, e.message);
    }
  }

  function _showTestResult(index, ok, message) {
    const el = document.querySelector(`.model-test-result[data-index="${index}"]`);
    if (!el) return;
    if (ok === null) { el.textContent = I18n.t("settings.models.btn.testing"); el.className = "model-test-result result-testing"; return; }
    el.textContent = ok ? `✓ ${message || I18n.t("settings.models.connected")}` : `✗ ${I18n.t("settings.models.testFail")}: ${message || I18n.t("settings.models.failed")}`;
    el.className   = `model-test-result ${ok ? "result-ok" : "result-fail"}`;
  }

  // ── Set as Default Model ───────────────────────────────────────────────────

  async function _setAsDefault(index) {
    const btn = document.querySelector(`.btn-card-grid-action[data-index="${index}"][data-action="default"]`);
    const target = _models[index];
    if (!target || !target.id) {
      alert(I18n.t("settings.models.setDefaultFailed"));
      return;
    }

    if (btn) {
      btn.disabled = true;
      const span = btn.querySelector("span");
      if (span) span.textContent = I18n.t("settings.models.btn.setting");
    }

    try {
      const res = await fetch(`/api/config/models/${encodeURIComponent(target.id)}/default`, {
        method: "POST"
      });
      const data = await res.json();

      if (data.ok) {
        if (btn) {
          const span = btn.querySelector("span");
          if (span) span.textContent = I18n.t("settings.models.btn.done");
        }
        setTimeout(() => { _load(); _loadMedia(); }, 800);
      } else {
        if (btn) {
          btn.disabled = false;
          const span = btn.querySelector("span");
          if (span) span.textContent = I18n.t("settings.models.btn.setDefault");
        }
        alert(data.error || I18n.t("settings.models.setDefaultFailed"));
      }
    } catch (e) {
      if (btn) {
        btn.disabled = false;
        const span = btn.querySelector("span");
        if (span) span.textContent = I18n.t("settings.models.btn.setDefault");
      }
      alert(I18n.t("settings.models.errorPrefix") + e.message);
    }
  }

  // ── Add / Remove model ───────────────────────────────────────────────────────

  function _addModel() {
    // Open modal in add mode (index = -1)
    _openModal(-1);
  }

  async function _removeModel(index) {
    if (_models.length <= 1) return;
    const modelName = _models[index]?.model || String(index + 1);
    const confirmed = await Modal.confirm(I18n.t("settings.models.confirmRemove", { model: modelName }));
    if (!confirmed) return;

    const target = _models[index];

    // Unsaved local card → just drop it from the local list, no server call.
    if (!target || !target.id) {
      _models.splice(index, 1);
      _renderCards();
      return;
    }

    try {
      const res = await fetch(`/api/config/models/${encodeURIComponent(target.id)}`, {
        method: "DELETE"
      });
      // Whatever the server says, reload to reflect the true state.
      // (On error, _load will re-show the model.)
      if (!res.ok) {
        const data = await res.json().catch(() => ({}));
        alert(data.error || I18n.t("settings.models.setDefaultFailed"));
      }
    } catch (_) { /* ignore */ }

    // Reload fresh state
    _load();
    _loadMedia();
  }

  // ── Helpers ──────────────────────────────────────────────────────────────────

  function _esc(str) {
    return (str || "").replace(/&/g, "&amp;").replace(/"/g, "&quot;").replace(/</g, "&lt;");
  }

  // ── Rerun onboard ────────────────────────────────────────────────────────────

  async function _rerunOnboard() {
    const btn = document.getElementById("btn-rerun-onboard");
    btn.disabled    = true;
    btn.textContent = I18n.t("settings.personalize.btn.starting");

    try {
      // Close settings panel and navigate to chat, then start the onboard session.
      // Onboard.startSoulSession() creates a new session, selects it, and sends /onboard.
      Router.navigate("chat");
      await Onboard.startSoulSession();
    } catch (e) {
      btn.disabled    = false;
      btn.textContent = I18n.t("settings.personalize.btn.rerun");
    }
  }

  // ── Browser Setup ─────────────────────────────────────────────────────────────

  async function _loadBrowserStatus() {
    try {
      const res  = await fetch("/api/browser/status");
      const data = await res.json();
      const desc        = document.getElementById("browser-status-desc");
      const btn         = document.getElementById("btn-browser-setup");
      const toggleWrap  = document.getElementById("browser-toggle-wrap");
      const toggleInput = document.getElementById("browser-toggle-input");
      const shotWrap    = document.getElementById("browser-screenshot-settings");

      // browser.yml missing → never set up, no toggle to offer
      if (data.configured === false) {
        desc.textContent = I18n.t("settings.browser.desc");
        btn.textContent  = I18n.t("settings.browser.btn");
        toggleWrap.style.display = "none";
        shotWrap.style.display   = "none";
        return;
      }

      // Configured — show toggle + reconfigure button
      const version = data.chrome_version ? ` (Chrome v${data.chrome_version})` : "";
      desc.textContent     = I18n.t(data.enabled ? "settings.browser.configured" : "settings.browser.disabled") + version;
      btn.textContent      = I18n.t("settings.browser.btn.reconfigure");
      toggleWrap.style.display = "inline-block";
      toggleInput.checked  = data.enabled;

      const toggleHint = I18n.t(data.enabled ? "settings.browser.toggle.turnOff" : "settings.browser.toggle.turnOn");
      toggleWrap.setAttribute("data-tooltip", toggleHint);
      toggleWrap.setAttribute("data-tooltip-pos", "top");
      toggleInput.setAttribute("aria-label", toggleHint);

      // Only bind once
      if (!toggleInput.dataset.bound) {
        toggleInput.dataset.bound = "1";
        toggleInput.addEventListener("change", _toggleBrowser);
      }

      _renderScreenshotSettings(data);
    } catch (_) { /* non-critical */ }
  }

  function _renderScreenshotSettings(data) {
    const wrap    = document.getElementById("browser-screenshot-settings");
    const quality = document.getElementById("browser-screenshot-quality");

    wrap.style.display = "flex";

    const limit = data.screenshot_max_base64_bytes;
    quality.querySelectorAll(".settings-segmented-btn").forEach((btn) => {
      btn.classList.toggle("active", Number(btn.dataset.bytes) === limit);
    });

    if (!quality.dataset.bound) {
      quality.dataset.bound = "1";
      quality.addEventListener("click", _onScreenshotQualityClick);
    }
  }

  async function _onScreenshotQualityClick(event) {
    const btn = event.target.closest(".settings-segmented-btn");
    if (!btn || btn.classList.contains("active")) return;
    await _saveScreenshotSettings({ screenshot_max_base64_bytes: Number(btn.dataset.bytes) });
  }

  async function _saveScreenshotSettings(payload) {
    try {
      const res  = await fetch("/api/browser/settings", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify(payload)
      });
      const data = await res.json();
      if (!data.ok) throw new Error(data.error || "save failed");
      _renderScreenshotSettings(data);
      Modal.toast(I18n.t("settings.browser.screenshot.saved"), "success");
    } catch (_) {
      Modal.toast(I18n.t("settings.browser.screenshot.saveFailed"), "error");
      await _loadBrowserStatus();
    }
  }

  async function _toggleBrowser() {
    const toggleInput = document.getElementById("browser-toggle-input");
    toggleInput.disabled = true;
    try {
      const res  = await fetch("/api/browser/toggle", { method: "POST" });
      const data = await res.json();
      if (!data.ok) {
        const err = new Error(data.error || "toggle failed");
        err.code = data.code;
        throw err;
      }
      await _loadBrowserStatus();
    } catch (e) {
      // Revert on failure — the switch must never claim a state the server rejected.
      toggleInput.checked = !toggleInput.checked;
      console.warn("[settings] browser toggle failed:", e);
      if (e.code === "not_configured") {
        // browser.yml vanished (or was never written) — fall back to the setup prompt.
        await _loadBrowserStatus();
        Modal.toast(I18n.t("settings.browser.toggle.notConfigured"), "error");
      } else {
        Modal.toast(I18n.t("settings.browser.toggle.failed"), "error");
      }
    } finally {
      toggleInput.disabled = false;
    }
  }

  async function _setupBrowser() {
    const btn = document.getElementById("btn-browser-setup");
    btn.disabled    = true;
    btn.textContent = I18n.t("settings.browser.btn.starting");
    try {
      const res = await fetch("/api/sessions", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ name: "🌐 Browser Setup", source: "setup" })
      });
      const data    = await res.json();
      const session = data.session;
      if (!session) throw new Error("No session returned");
      Sessions.add(session);
      Sessions.renderList();
      Sessions.setPendingMessage(session.id, "/browser-setup");
      Sessions.select(session.id);
    } catch (e) {
      btn.disabled    = false;
      btn.textContent = I18n.t("settings.browser.btn");
    }
  }

  // ── Network / Proxy ───────────────────────────────────────────────────────────

  async function _initNetworkSettings() {
    const urlInput = document.getElementById("settings-proxy-url");
    const saveBtn  = document.getElementById("btn-save-proxy-url");
    const clearBtn = document.getElementById("btn-clear-proxy-url");
    const status   = document.getElementById("settings-proxy-url-status");
    if (!urlInput || !saveBtn) return;

    try {
      const res  = await fetch("/api/config/settings");
      const data = await res.json();
      if (data.ok) {
        urlInput.value = data.proxy_url || "";
      }
    } catch (_) { /* non-critical */ }

    async function _patchProxyUrl(value, successKey) {
      status.textContent = "";
      status.className   = "model-test-result";
      try {
        const res  = await fetch("/api/config/settings", {
          method:  "PATCH",
          headers: { "Content-Type": "application/json" },
          body:    JSON.stringify({ proxy_url: value })
        });
        const data = await res.json();
        if (data.ok) {
          status.textContent = I18n.t(successKey);
          status.className   = "model-test-result result-ok";
        } else {
          status.textContent = data.error || I18n.t("settings.network.invalidUrl");
          status.className   = "model-test-result result-fail";
        }
      } catch (e) {
        status.textContent = e.message || I18n.t("settings.network.invalidUrl");
        status.className   = "model-test-result result-fail";
      }
    }

    if (!saveBtn.dataset.bound) {
      saveBtn.dataset.bound = "1";
      saveBtn.addEventListener("click", () => {
        _patchProxyUrl(urlInput.value.trim(), "settings.network.saved");
      });
    }

    if (clearBtn && !clearBtn.dataset.bound) {
      clearBtn.dataset.bound = "1";
      clearBtn.addEventListener("click", () => {
        urlInput.value = "";
        _patchProxyUrl("", "settings.network.cleared");
      });
    }
  }

  // ── Web Search ────────────────────────────────────────────────────────────────

  async function _initSearchSettings() {
    const trigger  = document.getElementById("settings-search-provider-trigger");
    const dropdown = document.getElementById("settings-search-provider-dropdown");
    const keyWrap = document.getElementById("search-key-wrap");
    const keyInput = document.getElementById("settings-search-key");
    const saveBtn = document.getElementById("btn-save-search");
    const testBtn = document.getElementById("btn-test-search");
    const status  = document.getElementById("settings-search-status");
    const dsHint  = document.getElementById("search-deepseek-hint");
    const builtinNote = document.getElementById("search-builtin-note");
    const customBtn = document.getElementById("btn-custom-searcher");
    if (!dropdown || !saveBtn) return;

    const DS_WEB = "deepseek_web";
    // Per-call billing for hosted web tools starts 2026-11-01 00:00 Beijing
    // time (UTC+8); before that the platform records calls at cost 0.
    const DS_BILLING_START_MS = Date.parse("2026-10-31T16:00:00Z");
    const defaultKeyPlaceholder = keyInput ? keyInput.placeholder : "";

    let select = dropdown.__customSelect;
    if (!select && trigger) {
      select = CustomSelect.init({
        trigger: trigger,
        dropdown: dropdown,
        onSelect: function (value) {
          if (keyInput) keyInput.value = _searchKeysMasked[value] || "";
          _syncKeyVisibility();
        }
      });
    }

    function _syncKeyVisibility() {
      const value = select ? select.value : "";
      keyWrap.style.display = value ? "" : "none";

      // Keep the trigger's i18n key in step with the selection, so a language
      // switch does not relabel the closed dropdown with another provider's name.
      const valueSpan = document.getElementById("settings-search-provider-value");
      if (valueSpan) {
        if (value === DS_WEB) {
          valueSpan.setAttribute("data-i18n", "settings.search.deepseek");
        } else if (value) {
          valueSpan.removeAttribute("data-i18n");
        } else {
          valueSpan.setAttribute("data-i18n", "settings.search.builtin");
        }
      }

      const isDeepSeek = value === DS_WEB;
      if (dsHint) {
        dsHint.style.display = isDeepSeek ? "" : "none";
        if (isDeepSeek) {
          const hintKey = Date.now() < DS_BILLING_START_MS
            ? "settings.search.deepseekHintFree"
            : "settings.search.deepseekHint";
          dsHint.setAttribute("data-i18n", hintKey);
          dsHint.textContent = I18n.t(hintKey);
        }
      }
      if (builtinNote) builtinNote.style.display = value ? "none" : "";
      if (keyInput) {
        keyInput.placeholder = isDeepSeek
          ? I18n.t("settings.search.deepseekKeyPlaceholder")
          : defaultKeyPlaceholder;
      }
      // Anything already shown refers to the provider the user just left.
      if (status) {
        status.textContent = "";
        status.className = "model-test-result";
      }
    }

    // Assigning onclick (not addEventListener) keeps re-opening Settings from
    // stacking duplicate handlers, since open() re-runs this initializer.
    if (customBtn) {
      customBtn.onclick = async () => {
        customBtn.disabled = true;
        try {
          Router.navigate("chat");
          await Sessions.startWith(I18n.t("settings.search.customPrompt"), {
            name: I18n.t("settings.search.customSessionName"),
          });
        } finally {
          customBtn.disabled = false;
        }
      };
    }

    try {
      const res  = await fetch("/api/config/search");
      const data = await res.json();
      if (data.ok) {
        const rows = (data.available || []).map(name =>
          `<div class="custom-select-option" data-value="${_esc(name)}">${_esc(name)}</div>`).join("");
        const deepseekRow =
          `<div class="custom-select-option" data-value="${DS_WEB}">${_esc(I18n.t("settings.search.deepseek"))}</div>`;
        dropdown.innerHTML =
          `<div class="custom-select-option" data-value="">${I18n.t("settings.search.builtin")}</div>` +
          deepseekRow +
          rows;
        _searchKeysMasked = data.keys_masked || {};
        if (select) select.setValue(data.provider || "");
        keyInput.value = _searchKeysMasked[data.provider] || "";
      }
    } catch (_) { /* non-critical */ }
    _syncKeyVisibility();

    function _showStatus(message, ok) {
      status.textContent = message;
      status.className   = `model-test-result ${ok ? "result-ok" : "result-fail"}`;
    }

    if (!saveBtn.dataset.bound) {
      saveBtn.dataset.bound = "1";
      saveBtn.addEventListener("click", async () => {
        status.textContent = "";
        status.className   = "model-test-result";

        const provider = select.value;
        const key = keyInput.value.trim();
        // DeepSeek falls back to the configured model key, so an empty field is
        // valid there. Every other searcher is a script that reads the key from
        // CLACKY_SEARCH_KEY and cannot run without one.
        if (provider && provider !== DS_WEB && !key) {
          _showStatus(I18n.t("settings.search.keyRequired"), false);
          return;
        }

        try {
          const res = await fetch("/api/config/search", {
            method:  "PATCH",
            headers: { "Content-Type": "application/json" },
            body:    JSON.stringify({ provider: select.value, key: key })
          });
          const data = await res.json();
          if (data.ok) {
            _searchKeysMasked = data.keys_masked || {};
            Modal.toast(I18n.t("settings.search.saved"), "success");
          } else {
            _showStatus(data.error || I18n.t("settings.search.failed"), false);
          }
        } catch (e) {
          _showStatus(e.message || I18n.t("settings.search.failed"), false);
        }
      });
    }

    if (testBtn && !testBtn.dataset.bound) {
      testBtn.dataset.bound = "1";
      testBtn.addEventListener("click", async () => {
        status.textContent = I18n.t("settings.search.testing");
        status.className   = "model-test-result";
        try {
          const res = await fetch("/api/config/search/test", {
            method:  "POST",
            headers: { "Content-Type": "application/json" },
            body:    JSON.stringify({ provider: select.value, key: keyInput.value })
          });
          const data = await res.json();
          _showStatus(data.message || (data.ok ? I18n.t("settings.search.ok") : I18n.t("settings.search.failed")), data.ok);
        } catch (e) {
          _showStatus(e.message || I18n.t("settings.search.failed"), false);
        }
      });
    }
  }

  // ── Brand & License ───────────────────────────────────────────────────────────

  // Whether the server was started with --brand-test (relaxed key validation).
  let _brandTestMode = false;
  let _loadedPlatformSource = "";
  const OFFICIAL_PLATFORM_SOURCE = "https://www.openclacky.com";

  async function _initPlatformSourceSettings() {
    const input = document.getElementById("settings-clacky-license-server");
    const saveBtn = document.getElementById("btn-save-clacky-license-server");
    const restoreBtn = document.getElementById("btn-restore-clacky-license-server");
    if (!input || !saveBtn) return;

    try {
      const res = await fetch("/api/config/settings");
      const data = await res.json();
      if (data.ok) {
        _loadedPlatformSource = data.clacky_license_server || "";
        input.value = _loadedPlatformSource;
      }
    } catch (_) { /* non-critical */ }
    _syncPlatformSourceButtons();

    if (!saveBtn.dataset.bound) {
      saveBtn.dataset.bound = "1";
      saveBtn.addEventListener("click", () => _savePlatformSource());
      input.addEventListener("keydown", e => {
        if (e.key === "Enter") _savePlatformSource();
      });
    }
    if (restoreBtn && !restoreBtn.dataset.bound) {
      restoreBtn.dataset.bound = "1";
      restoreBtn.addEventListener("click", () => {
        _savePlatformSource(OFFICIAL_PLATFORM_SOURCE);
      });
    }
  }

  function _platformSourceOrigin(value) {
    try {
      return new URL(value).origin.toLowerCase();
    } catch (_) {
      return value.trim();
    }
  }

  function _syncPlatformSourceButtons({ busy = false } = {}) {
    const saveBtn = document.getElementById("btn-save-clacky-license-server");
    const restoreBtn = document.getElementById("btn-restore-clacky-license-server");
    if (saveBtn) saveBtn.disabled = busy;
    if (restoreBtn) {
      const official = _platformSourceOrigin(OFFICIAL_PLATFORM_SOURCE);
      restoreBtn.disabled = busy ||
        _platformSourceOrigin(_loadedPlatformSource) === official;
    }
  }

  async function _savePlatformSource(sourceOverride = null) {
    const input = document.getElementById("settings-clacky-license-server");
    const saveBtn = document.getElementById("btn-save-clacky-license-server");
    const status = document.getElementById("settings-clacky-license-server-status");
    const source = typeof sourceOverride === "string"
      ? sourceOverride
      : input.value.trim();
    if (saveBtn.disabled) return;

    status.textContent = "";
    status.className = "model-test-result";
    if (!source) {
      status.textContent = I18n.t("settings.brand.source.required");
      status.className = "model-test-result result-fail";
      return;
    }

    const sourceChanged =
      _platformSourceOrigin(source) !== _platformSourceOrigin(_loadedPlatformSource);
    if (sourceChanged) {
      _syncPlatformSourceButtons({ busy: true });
      const confirmed = await Modal.confirm(I18n.t("settings.brand.source.confirm"));
      if (!confirmed) {
        _syncPlatformSourceButtons();
        return;
      }
    }

    _syncPlatformSourceButtons({ busy: true });
    saveBtn.textContent = I18n.t("settings.brand.source.saving");

    try {
      const res = await fetch("/api/config/settings", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ clacky_license_server: source })
      });
      const data = await res.json();
      if (!res.ok || !data.ok) {
        throw new Error(data.error || I18n.t("settings.brand.source.invalid"));
      }

      _loadedPlatformSource = data.clacky_license_server;
      input.value = _loadedPlatformSource;

      if (data.restarting) {
        status.textContent = I18n.t("settings.brand.source.reconnecting");
        status.className = "model-test-result result-ok";
        const reconnected = await _waitForPlatformSourceRestart();
        if (!reconnected) {
          throw new Error(I18n.t("settings.brand.source.reconnectFailed"));
        }
      }

      await Brand.refresh();
      status.textContent = I18n.t("settings.brand.source.saved");
      status.className = "model-test-result result-ok";
    } catch (e) {
      status.textContent = e.message || I18n.t("settings.brand.source.invalid");
      status.className = "model-test-result result-fail";
    } finally {
      _syncPlatformSourceButtons();
      saveBtn.textContent = I18n.t("settings.brand.source.save");
    }
  }

  async function _waitForPlatformSourceRestart() {
    // The old Worker can still answer HTTP while the Master is shutting it
    // down, so an HTTP success does not prove the new source is active. A full
    // WebSocket disconnect/reconnect cycle identifies the replacement Worker.
    let disconnected = !WS.ready;
    for (let attempt = 0; attempt < 40; attempt += 1) {
      if (!WS.ready) disconnected = true;
      if (disconnected && WS.ready) return true;
      await new Promise(resolve => setTimeout(resolve, 500));
    }
    return false;
  }

  // Load and render the current brand/license status in Settings.
  async function _loadBrand() {
    try {
      const res  = await fetch("/api/brand/status");
      const data = await res.json();
      _brandTestMode = !!data.test_mode;
      _renderBrandStatus(data);
    } catch (_) {
      // If the API is unreachable just leave both areas hidden — non-critical.
    }
  }

  function _renderBrandStatus(data) {
    const statusCard   = document.getElementById("brand-status-card");
    const activateForm = document.getElementById("brand-activate-form");

    if (data.branded && !data.needs_activation) {
      // Already activated — show status card, hide form
      statusCard.style.display   = "";
      activateForm.style.display = "none";

      document.getElementById("brand-status-name").textContent = data.product_name || "—";

      const badge = document.getElementById("brand-status-badge");
      if (data.warning) {
        // Use warning_type from backend for accurate badge display
        const wt = data.warning_type;
        let text, cls;
        if (wt === "expired") {
          text = I18n.t("settings.brand.badge.expired");
          cls  = "badge-expired";
        } else if (wt === "unreachable") {
          text = I18n.t("settings.brand.badge.unreachable");
          cls  = "badge-unreachable";
        } else {
          // "expiring" or legacy fallback
          text = I18n.t("settings.brand.badge.warning");
          cls  = "badge-expiring";
        }
        badge.textContent = text;
        badge.className   = "brand-status-value " + cls;
      } else {
        badge.textContent  = I18n.t("settings.brand.badge.active");
        badge.className    = "brand-status-value badge-active";
      }

      // Only "unreachable" is ambiguous on its own: it means heartbeats have
      // been failing past the grace period, not that the license is invalid.
      const hint = document.getElementById("brand-status-hint");
      if (hint) {
        if (data.warning && data.warning_type === "unreachable") {
          // CJK copy reads best with full-width brackets; latin locales don't.
          const note = I18n.t("settings.brand.hint.unreachable");
          hint.textContent   = I18n.lang() === "zh" ? `（${note}）` : `(${note})`;
          hint.style.display = "";
        } else {
          hint.style.display = "none";
        }
      }

      // Fetch full brand info for expiry date and support QR code
      fetch("/api/brand").then(r => r.json()).then(info => {
        const expiresEl = document.getElementById("brand-status-expires");
        if (info.license_expires_at) {
          expiresEl.textContent = new Date(info.license_expires_at).toLocaleDateString();
        } else {
          expiresEl.textContent = "—";
        }

        // Show homepage link if available
        const homepageRow  = document.getElementById("brand-status-homepage-row");
        const homepageLink = document.getElementById("brand-status-homepage");
        if (info.homepage_url && homepageRow && homepageLink) {
          homepageLink.href        = info.homepage_url;
          homepageLink.textContent = info.homepage_url;
          homepageRow.style.display = "";
        } else if (homepageRow) {
          homepageRow.style.display = "none";
        }

        // Show support contact if available
        const contactWrap = document.getElementById("brand-support-contact");
        const contactLink = document.getElementById("brand-support-contact-link");
        if (info.support_contact && contactWrap && contactLink) {
          const contact = info.support_contact;
          contactLink.textContent = contact;
          // Auto-detect mailto / http link
          if (contact.startsWith("http://") || contact.startsWith("https://")) {
            contactLink.href = contact;
          } else if (contact.includes("@")) {
            contactLink.href = "mailto:" + contact;
          } else {
            contactLink.href = "#";
            contactLink.style.cursor = "default";
          }
          contactWrap.style.display = "";
        } else if (contactWrap) {
          contactWrap.style.display = "none";
        }

        // Show support QR code if available
        const qrContainer = document.getElementById("brand-support-qr");
        const qrImg       = document.getElementById("brand-support-qr-img");
        if (info.support_qr_url && qrContainer && qrImg) {
          qrImg.src                 = info.support_qr_url;
          qrContainer.style.display = "";
          _initQrLightbox(info.support_qr_url, info.support_qr_label || null);
        } else if (qrContainer) {
          qrContainer.style.display = "none";
        }
      }).catch(() => {
        document.getElementById("brand-status-expires").textContent = "—";
      });

    } else {
      // Not activated (or needs activation) — show form, hide status card
      statusCard.style.display   = "none";
      activateForm.style.display = "";

      // Keep the activation prompt in sync when platform branding changes.
      const desc = activateForm.querySelector(".brand-activate-desc");
      if (desc) {
        desc.textContent = data.product_name
          ? I18n.t("settings.brand.descNamed", { name: data.product_name })
          : I18n.t("settings.brand.desc");
      }

      // Show "Get a serial number" link only when the brand vendor has
      // published a homepage_url (read from /api/brand). No homepage → no link.
      if (typeof Brand.applyGetSerialLink === "function") Brand.applyGetSerialLink();
    }
  }

  /** Return a user-friendly error message for license activation failures. */
  function _friendlyActivateError(rawError) {
    if (!rawError) return I18n.t("settings.brand.activationFailed");
    const lower = rawError.toLowerCase();
    if (lower.includes("timeout") || lower.includes("network error") ||
        lower.includes("execution expired") || lower.includes("failed to open")) {
      return I18n.t("settings.brand.networkRetry");
    }
    return rawError;
  }

  async function _activateLicense() {
    const input  = document.getElementById("settings-license-key");
    const btn    = document.getElementById("btn-settings-activate");
    const result = document.getElementById("settings-activate-result");
    const key    = input.value.trim();

    if (!key) {
      _showBrandResult(false, I18n.t("settings.brand.enterKey"));
      return;
    }

    // In brand-test mode skip strict key format validation so developers can use any test key.
    if (!_brandTestMode && !/^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{8}){4}$/.test(key)) {
      _showBrandResult(false, I18n.t("settings.brand.invalidFormat"));
      return;
    }

    btn.disabled    = true;
    btn.textContent = I18n.t("settings.brand.btn.activating");
    _showBrandResult(null, "");

    try {
      const res  = await fetch("/api/brand/activate", {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ license_key: key })
      });
      const data = await res.json();

      if (data.ok) {
        _showBrandResult(true, I18n.t("settings.brand.activated", { name: data.product_name || "configured" }));
        // Apply brand name and logo across the entire UI immediately
        if (data.product_name) Brand.applyBrandName(data.product_name);
        if (data.theme_color) _applyAccentColor(data.theme_color, { persist: true });
        Brand.clearBrandCache();
        Brand.applyHeaderLogo();
        // Refresh brand status flags (user_licensed may have flipped from false
        // to true if this is a creator-tier license) and repaint dependent UI:
        //   - Creator sidebar entry (hidden for brand consumers, shown otherwise)
        //   - Header owner badge (shown only for creator licenses)
        // Without this refresh the user would need to reload the page to see
        // the Creator Hub appear in the sidebar after activation.
        Brand.refresh().then(() => {
          if (typeof Creator !== "undefined" && Creator.updateSidebarVisibility) {
            Creator.updateSidebarVisibility();
          }
          if (typeof Brand.applyOwnerBadge === "function") Brand.applyOwnerBadge();
        });
        // Reload brand status card after short delay
        setTimeout(_loadBrand, 800);
        // Auto-navigate to brand skills tab after a brief moment so user sees the success message first
        setTimeout(() => {
          Router.navigate("skills");
          if (typeof Skills !== "undefined") Skills.openBrandSkillsTab();
        }, 1500);
      } else {
        _showBrandResult(false, _friendlyActivateError(data.error));
      }
    } catch (e) {
      // Fetch itself threw (network down, timeout, etc.) — always show retry message
      _showBrandResult(false, I18n.t("settings.brand.networkRetry"));
    } finally {
      btn.disabled    = false;
      btn.textContent = I18n.t("settings.brand.btn.activate");
    }
  }

  function _showBrandResult(ok, message) {
    const el = document.getElementById("settings-activate-result");
    if (!el) return;
    if (ok === null) { el.textContent = ""; el.className = "model-test-result"; return; }
    el.textContent = message;
    el.className   = "model-test-result " + (ok ? "result-ok" : "result-fail");
  }

  // ── Init ──────────────────────────────────────────────────────────────────────

  function _activateTab(targetTab) {
    const tab = Array.from(document.querySelectorAll("#settings-tabs .settings-tab"))
      .find(candidate => candidate.dataset.tab === targetTab);
    const panel = Array.from(document.querySelectorAll("#settings-body .settings-tab-content"))
      .find(candidate => candidate.dataset.tabContent === targetTab);
    if (!tab || !panel) return false;

    document.querySelectorAll("#settings-tabs .settings-tab").forEach(candidate =>
      candidate.classList.toggle("active", candidate === tab));

    document.querySelectorAll("#settings-body .settings-tab-content").forEach(content => {
      const isActive = content.dataset.tabContent === targetTab;
      content.classList.toggle("active", isActive);
      content.style.display = isActive ? "" : "none";
    });
    _activeTab = targetTab;
    return true;
  }

  function _initTabs() {
    const bar = document.getElementById("settings-tabs");
    if (!bar) return;

    // Delegated so extension tabs (mounted into the settings.tabs slot after
    // this runs) switch correctly without re-binding.
    bar.addEventListener("click", (e) => {
      const tab = e.target.closest(".settings-tab");
      if (!tab || !bar.contains(tab)) return;
      const targetTab = tab.dataset.tab;
      if (!targetTab) return;
      _activateTab(targetTab);
    });
  }

  function _applyAboutTabVisibility() {
    const branded  = typeof Brand !== "undefined" && Brand.branded;
    const tabBtn   = document.querySelector('#settings-tabs .settings-tab[data-tab="about"]');
    const tabPanel = document.querySelector('#settings-body .settings-tab-content[data-tab-content="about"]');
    if (!tabBtn || !tabPanel) return;

    if (branded) {
      tabBtn.style.display = "none";
      if (tabBtn.classList.contains("active")) {
        _activateTab("models");
      }
    } else {
      tabBtn.style.display = "";
    }
  }

  function _initLangBtns() {
    // Highlight the active language button on open
    document.querySelectorAll("#language-section .settings-lang-btn").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.lang === I18n.lang());
      btn.addEventListener("click", () => {
        I18n.setLang(btn.dataset.lang);
        // applyAll only rewrites static attributes; the info bar composes its
        // tooltips in JS, so refresh them once for the new language.
        if (typeof Sessions !== "undefined" && Sessions._lastSession) {
          Sessions.updateInfoBar(Sessions._lastSession);
        }
        document.querySelectorAll("#language-section .settings-lang-btn").forEach(b =>
          b.classList.toggle("active", b.dataset.lang === I18n.lang())
        );
      });
    });
  }

  // ── Advanced Settings ────────────────────────────────────────────────────────

  async function _loadAdvancedSettings() {
    try {
      const res = await fetch("/api/config/settings");
      const data = await res.json();
      if (data.ok) {
        const comp = document.getElementById("settings-compression-toggle");
        const cache = document.getElementById("settings-prompt-caching-toggle");
        const mem = document.getElementById("settings-memory-update-toggle");
        const inject = document.getElementById("settings-memory-inject-toggle");
        if (comp) comp.checked = data.enable_compression !== false;
        if (cache) cache.checked = data.enable_prompt_caching !== false;
        if (mem) mem.checked = data.memory_update_enabled !== false;
        if (inject) inject.checked = data.memory_inject_enabled === true;
        const chatOnly = document.getElementById("settings-chat-only-toggle");
        if (chatOnly) chatOnly.checked = data.chat_only === true;
      }
    } catch (e) {
      console.error("Failed to load advanced settings:", e);
    }
  }

  async function _saveAdvancedSetting(key, value) {
    try {
      await fetch("/api/config/settings", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ [key]: value })
      });
    } catch (e) {
      console.error("Failed to save setting:", e);
    }
  }

  // ── Default agent ────────────────────────────────────────────────────────────
  // Agent used for new sessions, sidebar quick-create and channel sessions.

  let _defaultAgentSelect = null;

  function _agentLabel(a) {
    return (I18n.lang() === "zh" && a.title_zh) ? a.title_zh : (a.title || a.id);
  }

  async function _loadDefaultAgent() {
    const wrap = document.getElementById("settings-default-agent");
    if (!wrap) return;
    try {
      const res = await fetch("/api/agents");
      const data = await res.json();
      const agents = ((data && data.agents) || []).filter((a) => !a.hidden);
      const current = (data && data.default_agent) || "general";
      const dropdown = wrap.querySelector(".custom-select-dropdown");
      dropdown.innerHTML = agents.map((a) =>
        `<div class="custom-select-option${a.id === current ? " selected" : ""}" data-value="${_esc(a.id)}" data-label="${_esc(_agentLabel(a))}">${_esc(_agentLabel(a))}</div>`
      ).join("");
      if (!_defaultAgentSelect) {
        _defaultAgentSelect = CustomSelect.init({
          trigger: wrap.querySelector(".custom-select-trigger"),
          dropdown,
          anchor: wrap,
          portal: true,
          onSelect: (value) => _saveDefaultAgent(value),
        });
      }
      const found = agents.find((a) => a.id === current);
      _defaultAgentSelect.setValue(current, found ? _agentLabel(found) : current);
    } catch (e) {
      console.error("Failed to load default agent:", e);
    }
  }

  async function _saveDefaultAgent(id) {
    try {
      const res = await fetch("/api/config/settings", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ default_agent: id })
      });
      if (!res.ok) throw new Error((await res.json()).error || res.status);
      Modal.toast(I18n.t("settings.defaultAgent.saved"), "success");
    } catch (e) {
      console.error("Failed to save default agent:", e);
      Modal.toast(I18n.t("settings.defaultAgent.saveFailed"), "error");
      _loadDefaultAgent();
    }
  }

  // ── Default working directory ────────────────────────────────────────────────
  // New sessions, quick-create and channel sessions start here; a selected
  // project's own directory still wins on session creation.

  async function _loadDefaultWorkingDir() {
    const el = document.getElementById("settings-default-working-dir");
    if (!el) return;
    try {
      const res = await fetch("/api/config/settings");
      if (!res.ok) return;
      const data = await res.json();
      const dir = (data && data.default_working_dir) || "";
      el.textContent = dir;
      el.title = dir;
    } catch (e) {
      console.error("Failed to load default working directory:", e);
    }
  }

  async function _changeDefaultWorkingDir() {
    const el = document.getElementById("settings-default-working-dir");
    const current = el ? el.textContent : "";
    const picked = await window.openDirectoryPicker(current, null);
    if (!picked) return;
    try {
      const res = await fetch("/api/config/settings", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ default_working_dir: picked })
      });
      if (!res.ok) throw new Error((await res.json()).error || res.status);
      Modal.toast(I18n.t("settings.defaultWorkingDir.saved"), "success");
    } catch (e) {
      console.error("Failed to save default working directory:", e);
      Modal.toast(I18n.t("settings.defaultWorkingDir.saveFailed"), "error");
    }
    _loadDefaultWorkingDir();
  }

  function _initAdvancedSettings() {
    _loadAdvancedSettings();
    document.getElementById("settings-compression-toggle")?.addEventListener("change", (e) => {
      _saveAdvancedSetting("enable_compression", e.target.checked);
    });
    document.getElementById("settings-prompt-caching-toggle")?.addEventListener("change", (e) => {
      _saveAdvancedSetting("enable_prompt_caching", e.target.checked);
    });
    document.getElementById("settings-memory-update-toggle")?.addEventListener("change", (e) => {
      _saveAdvancedSetting("memory_update_enabled", e.target.checked);
    });
    document.getElementById("settings-memory-inject-toggle")?.addEventListener("change", (e) => {
      _saveAdvancedSetting("memory_inject_enabled", e.target.checked);
    });

    // Chat-only needs an access key on the server; the API rejects the PATCH
    // with 422 when none is configured, so the switch rolls back on failure.
    document.getElementById("settings-chat-only-toggle")?.addEventListener("change", async (e) => {
      const want = e.target.checked;
      try {
        const res = await fetch("/api/config/settings", {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ chat_only: want }),
        });
        const data = await res.json().catch(() => ({}));
        if (!res.ok) throw new Error(data.error || ("HTTP " + res.status));
        Modal.toast(I18n.t("settings.chatOnly.saved"), "success");
      } catch (err) {
        console.error("Failed to save chat_only:", err);
        e.target.checked = !want;
        Modal.toast(I18n.t("settings.chatOnly.saveFailed"), "error");
      }
    });

    const adminRow = document.getElementById("chat-only-admin-row");
    if (adminRow && window.CLACKY_CHAT_ONLY_ADMIN === true) adminRow.style.display = "";
    document.getElementById("btn-exit-admin-mode")?.addEventListener("click", () => {
      document.cookie = "clacky_access_key=; path=/; max-age=0; SameSite=Strict";
      localStorage.removeItem("clacky-access-key");
      location.href = "/";
    });
  }

  // ── About Tab ───────────────────────────────────────────────────────────────

  async function _loadAboutInfo() {
    try {
      const res = await fetch("/api/version");
      const data = await res.json();
      if (data.current) {
        const el = document.getElementById("about-version");
        if (el) el.textContent = `v${data.current}`;
      }
    } catch (e) {
      console.error("Failed to load version info:", e);
    }
  }


  // ── Media generation (Settings → Models tab, below the model cards) ───
  // Per-kind tri-state: off / auto (derive from default) / custom (user-set).
  // Backend API:
  //   GET   /api/config/media                 → { media: { image: {...}, ... }, default_provider: {...} }
  //   PATCH /api/config/media/:kind           → body { source: "off"|"auto"|"custom", model?, base_url?, api_key?, anthropic_format? }
  // The state object per kind:
  //   { source, configured, model, base_url, api_key_masked, provider, available }

  const MEDIA_KINDS = ["image", "video", "audio", "stt", "video_understanding", "ocr"];

  // Capability glyph shown before each row title, so the six rows can be
  // told apart at a glance. Stroke icons (24×24, currentColor) in the same
  // line style as the rest of the settings UI.
  const MEDIA_KIND_ICONS = {
    image: '<rect x="3" y="3" width="18" height="18" rx="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-3.1-3.1a2 2 0 0 0-2.8 0L6 21"/>',
    video: '<rect x="2" y="6" width="14" height="12" rx="2"/><path d="m22 8-6 4 6 4V8Z"/>',
    audio: '<path d="M11 5 6 9H2v6h4l5 4V5Z"/><path d="M15.54 8.46a5 5 0 0 1 0 7.07"/><path d="M19.07 4.93a10 10 0 0 1 0 14.14"/>',
    stt:   '<rect x="9" y="2" width="6" height="12" rx="3"/><path d="M19 10v1a7 7 0 0 1-14 0v-1"/><path d="M12 18v4"/><path d="M8 22h8"/>',
    video_understanding: '<rect x="2" y="4" width="20" height="16" rx="2"/><path d="m10 9 5 3-5 3V9Z"/>',
    ocr:   '<path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12Z"/><circle cx="12" cy="12" r="3"/>'
  };

  function _mediaKindIcon(kind) {
    const el = document.createElement("span");
    el.className = "media-kind-icon";
    el.dataset.kind = kind;
    el.setAttribute("aria-hidden", "true");
    el.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" ' +
      'stroke-linecap="round" stroke-linejoin="round">' + (MEDIA_KIND_ICONS[kind] || "") + "</svg>";
    return el;
  }

  // "[vendor mark] Friendly Name" — reuses the model list's vendor badge so
  // a sidecar model looks the same here as it does in the model picker.
  function _mediaModelChip(modelId, text, extraClass) {
    const el = document.createElement("span");
    el.className = "media-model-chip" + (extraClass ? " " + extraClass : "");
    if (modelId) el.appendChild(ModelPicker.vendorBadge(modelId));
    const label = document.createElement("span");
    label.className = "media-model-chip-label";
    label.textContent = text || modelId || "";
    el.appendChild(label);
    return el;
  }

  let _mediaState = null;
  let _mediaDefaults = null;
  const _mediaCustomDraft = {};

  async function _loadMedia() {
    const container = document.getElementById("media-rows");
    if (!container) return;
    container.innerHTML = `<div class="settings-loading">${I18n.t("settings.media.loading")}</div>`;
    try {
      const [mediaRes, ocrRes] = await Promise.all([
        fetch("/api/config/media"),
        fetch("/api/config/ocr")
      ]);
      const mediaData = await mediaRes.json();
      const ocrData   = await ocrRes.json();
      _mediaState = mediaData.media || {};
      _mediaDefaults = mediaData.default_provider || {};
      _mediaState["ocr"] = ocrData.ocr || { source: "off", available: [] };
      _mediaDefaults["ocr"] = ocrData.default_provider || { available: [] };
      _renderMediaRows();
    } catch (e) {
      container.innerHTML = `<div class="settings-error">${I18n.t("settings.media.error", { msg: e.message })}</div>`;
    }
  }

  // Promo for OpenClacky AI Keys: one key unlocks every secondary model.
  // Hidden once dismissed, or when the default provider is already openclacky
  // (nothing to sell). White-label builds show it too, same as the model-modal
  // hint.
  function _updateMediaPromo() {
    const promo = document.getElementById("media-promo");
    if (!promo) return;
    const provider = Object.values(_mediaDefaults || {})
      .map(d => d && d.provider)
      .find(Boolean);
    const show = !_aiKeysPromoDismissed() && provider !== "openclacky";
    promo.style.display = show ? "" : "none";
  }

  function _renderMediaRows() {
    _updateMediaPromo();
    const container = document.getElementById("media-rows");
    if (!container) return;
    container.innerHTML = "";
    MEDIA_KINDS.forEach(kind => {
      container.appendChild(_renderMediaRow(kind));
    });
  }

  function _refreshKindRows(_kind) {
    _renderMediaRows();
  }

  async function _reloadKind(_kind) {
    await _loadMedia();
  }

  function _renderMediaRow(kind) {
    const state = (_mediaState && _mediaState[kind]) || { source: "off", available: [] };
    const def   = (_mediaDefaults && _mediaDefaults[kind]) || { available: [] };
    const autoAvailable = !!(def && def.model);
    const isCustomEditing = state.source === "custom" && (!state.configured || _mediaCustomDraft[kind]);
    const primaryNoteKey = kind === "ocr" ? "settings.media.vision.primary"
      : kind === "video_understanding" ? "settings.media.video.primary" : null;
    const isPrimary = !!primaryNoteKey && state.source === "auto" && state.primary;

    const row = document.createElement("div");
    row.className = "media-row";
    if (!isPrimary && (isCustomEditing || (state.source === "auto" && state.configured) || (state.source === "custom" && state.configured))) {
      row.classList.add("is-expanded");
    }
    row.dataset.kind = kind;

    // Compact head: title · segmented · status
    const head = document.createElement("div");
    head.className = "media-row-head";

    const title = document.createElement("span");
    title.className = "media-row-title";
    title.appendChild(_mediaKindIcon(kind));
    const titleText = document.createElement("span");
    titleText.textContent = I18n.t(`settings.media.kind.${kind}`);
    title.appendChild(titleText);
    head.appendChild(title);

    // When the default chat model already supports vision (OCR) or video
    // understanding, the sidecar reuses it automatically — there's nothing to
    // choose, so show a single read-only note instead of the tri-state switcher.
    if (isPrimary) {
      const note = document.createElement("span");
      note.className = "media-row-status media-vision-primary-note";
      note.textContent = I18n.t(primaryNoteKey);
      head.appendChild(note);

      const model = document.createElement("span");
      model.className = "media-vision-primary-model";
      if (state.model) model.appendChild(_mediaModelChip(state.model, state.model));
      head.appendChild(model);

      row.appendChild(head);
      return row;
    }

    const seg = document.createElement("div");
    seg.className = "media-row-segmented";
    ["off", "auto", "custom"].forEach(src => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.dataset.source = src;
      btn.textContent = I18n.t(`settings.media.source.${src}`);
      if (state.source === src) btn.classList.add("is-active");
      if (src === "auto" && !autoAvailable) {
        btn.disabled = true;
        btn.title = I18n.t("settings.media.auto.disabledTitle");
      } else {
        btn.addEventListener("click", () => _onMediaSourceClick(kind, src));
      }
      seg.appendChild(btn);
    });
    head.appendChild(seg);

    const status = document.createElement("span");
    status.className = "media-row-status";
    const statusText = _mediaStatusText(kind, state, def);
    if (statusText) {
      status.appendChild(_mediaModelChip(state.model, statusText));
      status.title = state.model || "";
    }
    head.appendChild(status);

    row.appendChild(head);

    const detail = _renderMediaDetail(kind, state, def);
    if (detail) row.appendChild(detail);

    return row;
  }

  function _mediaStatusText(kind, state, def) {
    if (state.source === "off") return "";
    if (state.source === "auto") {
      if (state.configured && state.model) {
        const aliases = (state.aliases && typeof state.aliases === "object") ? state.aliases : {};
        return aliases[state.model] || state.model;
      }
      return "";
    }
    return "";
  }

  function _renderMediaDetail(kind, state, def) {
    if (state.source === "off") return null;

    if (state.source === "auto") {
      if (state.configured && state.model) {
        const wrap = document.createElement("div");
        wrap.className = "media-row-detail";

        const providerLine = document.createElement("div");
        providerLine.className = "media-provider-line";
        const pLabel = document.createElement("span");
        pLabel.className = "media-provider-label";
        pLabel.textContent = I18n.t("settings.media.field.provider");
        const pVal = document.createElement("span");
        pVal.className = "media-provider-value";
        pVal.textContent = state.provider || "—";
        providerLine.appendChild(pLabel);
        providerLine.appendChild(pVal);
        wrap.appendChild(providerLine);

        const modelField = _buildField(I18n.t("settings.media.field.model"));
        const opts = Array.isArray(state.available) ? state.available : [];
        const aliases = (state.aliases && typeof state.aliases === "object") ? state.aliases : {};
        // Friendly label: "Nano Banana 2.1 — 推荐 · 日常出图…". Raw model IDs
        // mean nothing to end users, so the alias leads and an optional
        // one-line hint (i18n key settings.media.modelHint.<id>) explains
        // when to pick it. Falls back to the raw ID when no alias exists.
        const hintOf = (m) => {
          const key = `settings.media.modelHint.${m}`;
          const h = I18n.t(key);
          return h === key ? "" : h;
        };
        const nameOf  = (m) => aliases[m] || m;
        const labelOf = (m) => {
          const hint = hintOf(m);
          return hint ? `${nameOf(m)} — ${hint}` : nameOf(m);
        };
        if (opts.length > 1) {
          // Custom dropdown instead of a native <select>: native options
          // cannot render the vendor mark next to each model name.
          const wrapper = document.createElement("div");
          wrapper.className = "custom-select-wrapper media-model-select";

          const trigger = document.createElement("div");
          trigger.className = "custom-select-trigger";
          trigger.tabIndex = 0;
          const valueSpan = document.createElement("span");
          valueSpan.className = "custom-select-value";
          const renderValue = (m) => {
            valueSpan.innerHTML = "";
            valueSpan.appendChild(_mediaModelChip(m, labelOf(m)));
            trigger.title = m;
          };
          renderValue(state.model);
          trigger.appendChild(valueSpan);
          trigger.insertAdjacentHTML("beforeend",
            '<svg class="custom-select-arrow" fill="none" stroke="currentColor" viewBox="0 0 24 24">' +
            '<path stroke-linecap="round" stroke-linejoin="round" d="M19 9l-7 7-7-7"/></svg>');

          const dropdown = document.createElement("div");
          dropdown.className = "custom-select-dropdown media-model-dropdown";
          opts.forEach(m => {
            const o = document.createElement("div");
            o.className = "custom-select-option" + (m === state.model ? " selected" : "");
            o.dataset.value = m;
            o.title = m;
            o.appendChild(_mediaModelChip(m, labelOf(m)));
            dropdown.appendChild(o);
          });

          wrapper.appendChild(trigger);
          wrapper.appendChild(dropdown);

          const cs = CustomSelect.init({
            trigger,
            dropdown,
            portal: true,
            onSelect: async (picked) => {
              // CustomSelect.setValue wrote plain text; restore the chip.
              renderValue(picked);
              if (picked === state.model) return;
              const payload = picked === (def && def.model)
                ? { source: "auto" }
                : { source: "auto", model: picked };
              wrapper.classList.add("is-disabled");
              _setMediaResult(kind, "testing", I18n.t("settings.media.action.saving"));
              try {
                await _saveMediaConfig(kind, payload);
                await _reloadKind(kind);
              } catch (e) {
                wrapper.classList.remove("is-disabled");
                cs.setValue(state.model, "");
                renderValue(state.model);
                _setMediaResult(kind, "fail", e.message);
              }
            }
          });
          modelField.appendChild(wrapper);
        } else {
          const ro = document.createElement("div");
          ro.className = "media-auto-readonly";
          ro.appendChild(_mediaModelChip(state.model, labelOf(state.model)));
          modelField.appendChild(ro);
        }
        wrap.appendChild(modelField);

        if (state.stale && state.requested_model) {
          const warn = document.createElement("div");
          warn.className = "media-row-hint is-warning";
          warn.textContent = I18n.t("settings.media.auto.stale", {
            requested: nameOf(state.requested_model),
            current:   nameOf(state.model)
          });
          wrap.appendChild(warn);
        } else {
          const hint = document.createElement("div");
          hint.className = "media-row-hint";
          hint.textContent = I18n.t("settings.media.auto.followsDefault");
          wrap.appendChild(hint);
        }

        wrap.appendChild(_buildMediaResult(kind));

        return wrap;
      }
      const wrap = document.createElement("div");
      wrap.className = "media-row-detail is-warning";
      const hasDefault = def && def.provider;
      wrap.innerHTML = `<div>${hasDefault ? I18n.t("settings.media.auto.unsupported") : I18n.t("settings.media.auto.noDefaultModel")}</div>`;
      return wrap;
    }

    // custom
    if (state.configured && !_mediaCustomDraft[kind]) {
      const wrap = document.createElement("div");
      wrap.className = "media-row-detail";

      const list = document.createElement("div");
      list.className = "media-custom-readonly-list";
      [
        ["settings.media.field.model",   state.model],
        ["settings.media.field.baseUrl", state.base_url],
        ["settings.media.field.apiKey",  state.api_key_masked]
      ].forEach(([lk, v]) => {
        const row = document.createElement("div");
        row.className = "media-custom-readonly-row";
        const lbl = document.createElement("span");
        lbl.className = "media-custom-readonly-label";
        lbl.textContent = I18n.t(lk);
        const val = document.createElement("span");
        val.className = "media-custom-readonly-value";
        if (lk === "settings.media.field.model" && v) {
          val.appendChild(_mediaModelChip(v, v));
        } else {
          val.textContent = v || "—";
        }
        row.appendChild(lbl);
        row.appendChild(val);
        list.appendChild(row);
      });
      wrap.appendChild(list);

      const actions = document.createElement("div");
      actions.className = "media-row-actions";

      const editBtn = document.createElement("button");
      editBtn.type = "button";
      editBtn.className = "btn-secondary media-row-btn-sm";
      editBtn.textContent = I18n.t("settings.media.action.edit");
      editBtn.addEventListener("click", () => {
        _mediaCustomDraft[kind] = {
          model:    state.model || "",
          base_url: state.base_url || "",
          api_key:  ""
        };
        _refreshKindRows(kind);
      });

      const testBtn = document.createElement("button");
      testBtn.type = "button";
      testBtn.className = "btn-secondary media-row-btn-sm";
      testBtn.textContent = I18n.t("settings.media.action.test");
      testBtn.addEventListener("click", async () => {
        testBtn.disabled = true;
        editBtn.disabled = true;
        _setMediaResult(kind, "testing", I18n.t("settings.media.testing"));
        try {
          const r = await _testMediaConfig(kind, {
            model:    state.model,
            base_url: state.base_url,
            api_key:  state.api_key_masked
          });
          _setMediaResult(kind, r.ok ? "ok" : "fail", r.message || "");
        } finally {
          testBtn.disabled = false;
          editBtn.disabled = false;
        }
      });

      actions.appendChild(testBtn);
      actions.appendChild(editBtn);
      wrap.appendChild(actions);

      wrap.appendChild(_buildMediaResult(kind));
      return wrap;
    }

    // edit form
    const draft = _mediaCustomDraft[kind] || { model: "", base_url: "", api_key: "" };
    const wrap = document.createElement("div");
    wrap.className = "media-row-detail";

    const fields = document.createElement("div");
    fields.className = "media-custom-fields";

    const mkInput = (labelKey, fieldName, type, placeholder, initial) => {
      const f = _buildField(I18n.t(labelKey));
      const inp = document.createElement("input");
      inp.type = type;
      inp.className = "field-input";
      inp.value = initial || "";
      inp.placeholder = placeholder;
      inp.dataset.field = fieldName;
      inp.addEventListener("input", () => {
        _mediaCustomDraft[kind] = _mediaCustomDraft[kind] || {};
        _mediaCustomDraft[kind][fieldName] = inp.value;
      });
      f.appendChild(inp);
      return f;
    };
    fields.appendChild(mkInput("settings.media.field.model",   "model",    "text",     "gpt-image-1",                draft.model));
    fields.appendChild(mkInput("settings.media.field.baseUrl", "base_url", "text",     "https://api.openai.com/v1",  draft.base_url));
    fields.appendChild(mkInput("settings.media.field.apiKey",  "api_key",  "password", I18n.t("settings.media.apiKey.placeholder"), draft.api_key));
    wrap.appendChild(fields);

    const result = _buildMediaResult(kind);
    wrap.appendChild(result);

    const actions = document.createElement("div");
    actions.className = "media-row-actions";

    const cancelBtn = document.createElement("button");
    cancelBtn.type = "button";
    cancelBtn.className = "btn-secondary media-row-btn-sm";
    cancelBtn.textContent = I18n.t("settings.media.action.cancel");
    cancelBtn.addEventListener("click", () => {
      delete _mediaCustomDraft[kind];
      if (!state.configured) {
        const fallback = (_mediaDefaults && _mediaDefaults[kind] && _mediaDefaults[kind].model) ? "auto" : "off";
        _mediaState[kind] = { ..._mediaState[kind], source: fallback };
      }
      _refreshKindRows(kind);
    });

    const saveBtn = document.createElement("button");
    saveBtn.type = "button";
    saveBtn.className = "btn-primary media-row-btn-sm";
    saveBtn.textContent = I18n.t("settings.media.action.save");
    saveBtn.addEventListener("click", async () => {
      const d = _mediaCustomDraft[kind] || {};
      saveBtn.disabled = true;
      cancelBtn.disabled = true;
      _setMediaResult(kind, "testing", I18n.t("settings.media.action.saving"));
      try {
        await _saveMediaConfig(kind, {
          source:   "custom",
          model:    (d.model || "").trim(),
          base_url: (d.base_url || "").trim(),
          api_key:  d.api_key || ""
        });
        delete _mediaCustomDraft[kind];
        await _reloadKind(kind);
      } catch (e) {
        saveBtn.disabled = false;
        cancelBtn.disabled = false;
        _setMediaResult(kind, "fail", e.message);
      }
    });

    actions.appendChild(cancelBtn);
    actions.appendChild(saveBtn);
    wrap.appendChild(actions);

    return wrap;
  }

  function _buildField(labelText) {
    const f = document.createElement("div");
    f.className = "model-field";
    const label = document.createElement("span");
    label.className = "field-label";
    label.textContent = labelText;
    f.appendChild(label);
    return f;
  }

  function _buildMediaResult(kind) {
    const el = document.createElement("div");
    el.className = "model-test-result";
    el.dataset.mediaKind = kind;
    return el;
  }

  function _setMediaResult(kind, status, message) {
    const el = document.querySelector(`.model-test-result[data-media-kind="${kind}"]`);
    if (!el) return;
    el.className = `model-test-result result-${status}`;
    if (!message) {
      el.textContent = "";
      return;
    }
    const prefix = status === "ok" ? "✓ " : status === "fail" ? "✗ " : "";
    el.textContent = prefix + message;
  }

  async function _onMediaSourceClick(kind, source) {
    const cur = (_mediaState && _mediaState[kind]) || {};
    if (cur.source === source && source !== "custom") return;

    if (source === "custom") {
      if (cur.source !== "custom" && !_mediaCustomDraft[kind]) {
        const sc = cur.saved_custom;
        _mediaCustomDraft[kind] = {
          model:    (sc && sc.model) || "",
          base_url: (sc && sc.base_url) || "",
          api_key:  cur.api_key_masked || ""
        };
      }
      _mediaState[kind] = { ...cur, source: "custom" };
      _renderMediaRows();
      return;
    }

    try {
      await _saveMediaConfig(kind, { source });
      delete _mediaCustomDraft[kind];
      await _loadMedia();
    } catch (e) {
      _renderMediaRows();
      _setMediaResult(kind, "fail", e.message);
    }
  }

  async function _saveMediaConfig(kind, body) {
    const url = kind === "ocr" ? `/api/config/ocr` : `/api/config/media/${kind}`;
    const res = await fetch(url, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body)
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok || data.error) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    return data;
  }

  // Translate a media-test result code (e.g. "auth_failed") into the current
  // locale; params fill {{placeholders}}. Unknown codes fall back to the
  // server-provided message (or empty string).
  function _mediaTestMessage(code, params, fallback) {
    if (code) {
      const key = `settings.media.test.${code}`;
      const text = I18n.t(key, params || {});
      if (text !== key) return text;
    }
    return fallback || "";
  }

  async function _testMediaConfig(kind, { model, base_url, api_key }) {
    try {
      const url = kind === "ocr" ? `/api/config/ocr/test` : `/api/config/media/test`;
      const payload = kind === "ocr"
        ? { model, base_url, api_key }
        : { kind, model, base_url, api_key };
      const res = await fetch(url, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload)
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) {
        const code = data.code || data.error;
        return {
          ok: false,
          message: _mediaTestMessage(code, data.params, data.error || `HTTP ${res.status}`)
        };
      }
      return { ...data, message: _mediaTestMessage(data.code, data.params, data.message || "") };
    } catch (e) {
      return {
        ok: false,
        message: _mediaTestMessage("network_error", { message: e.message }, e.message)
      };
    }
  }


  function init() {
    _initTabs();
    _initModal();
    _initAdvancedSettings();
    _loadAboutInfo();
    document.getElementById("btn-add-model").addEventListener("click", _addModel);
    document.getElementById("model-search").addEventListener("input", (e) => {
      _modelSearchQuery = e.target.value;
      _renderCards();
    });
    const providerFilterWrap = document.getElementById("model-provider-filter");
    if (providerFilterWrap && window.CustomSelect) {
      _providerFilterSelect = window.CustomSelect.init({
        trigger: providerFilterWrap.querySelector(".custom-select-trigger"),
        dropdown: providerFilterWrap.querySelector(".custom-select-dropdown"),
        onSelect: (value) => {
          _modelProviderFilter = value;
          _renderCards();
        }
      });
    }
    document.getElementById("btn-rerun-onboard").addEventListener("click", _rerunOnboard);
    document.getElementById("btn-change-working-dir")?.addEventListener("click", _changeDefaultWorkingDir);
    document.getElementById("btn-browser-setup").addEventListener("click", _setupBrowser);

    document.getElementById("btn-settings-activate").addEventListener("click", _activateLicense);
    document.getElementById("settings-license-key").addEventListener("keydown", e => {
      if (e.key === "Enter") _activateLicense();
    });

    // "Get a Serial Number" → opens the brand vendor's homepage in a new tab.
    // URL comes from /api/brand `homepage_url`, stashed on the button's dataset
    // by Brand.applyGetSerialLink(). If no homepage is configured the whole
    // row stays hidden, so this listener is effectively unreachable in that
    // case; the guard is purely defensive.
    document.getElementById("btn-get-serial")?.addEventListener("click", (e) => {
      const url = e.currentTarget.dataset.homepageUrl;
      if (url) window.open(url, "_blank", "noopener,noreferrer");
    });
    document.getElementById("btn-rebind-license").addEventListener("click", async () => {
      const confirmed = await Modal.confirm(I18n.t("settings.brand.confirmRebind"));
      if (!confirmed) return;
      // Show the form again so user can enter a new key
      document.getElementById("brand-status-card").style.display   = "none";
      document.getElementById("brand-activate-form").style.display = "";
      document.getElementById("settings-license-key").value = "";
      document.getElementById("settings-license-key").focus();
    });

    document.getElementById("btn-unbind-license").addEventListener("click", async () => {
      const confirmed = await Modal.confirm(I18n.t("settings.brand.confirmUnbind"));
      if (!confirmed) return;

      try {
        const res = await fetch("/api/brand/license", { method: "DELETE" });
        const data = await res.json();

        if (data.ok) {
          // Clear brand name and logo from header
          Brand.applyBrandName("OpenClacky");
          Brand.clearBrandCache();
          Brand.applyHeaderLogo();
          const userAccent = (() => { try { return localStorage.getItem("clacky-accent-color"); } catch (_) { return null; } })();
          _applyAccentColor(userAccent || ACCENT_DEFAULT, { persist: false });
          // Reset Skills panel state (hide Brand Skills tab, switch to My Skills)
          if (typeof Skills !== "undefined" && Skills.resetAfterUnbind) {
            Skills.resetAfterUnbind();
          }
          // Refresh brand flags so the sidebar creator entry and owner badge
          // reflect the now-unbound state without a page reload.
          Brand.refresh().then(() => {
            if (typeof Creator !== "undefined" && Creator.updateSidebarVisibility) {
              Creator.updateSidebarVisibility();
            }
            if (typeof Brand.applyOwnerBadge === "function") Brand.applyOwnerBadge();
          });
          // Hide status card, show activation form
          document.getElementById("brand-status-card").style.display   = "none";
          document.getElementById("brand-activate-form").style.display = "";
          document.getElementById("settings-license-key").value = "";
          _showBrandResult(true, I18n.t("settings.brand.unbindSuccess"));
          // Reload brand status after a brief delay
          setTimeout(_loadBrand, 800);
        } else {
          _showBrandResult(false, data.error || I18n.t("settings.brand.unbindFailed"));
        }
      } catch (e) {
        _showBrandResult(false, I18n.t("settings.brand.networkRetry"));
      }
    });

    _initLangBtns();
    _initFontBtns();
    _initCurrencyBtns();
    _initAccentColorBtns();
    _initBgThemeCards();

    const mediaPromoClose = document.getElementById("media-promo-close");
    if (mediaPromoClose) {
      const dismissLabel = I18n.t("settings.promo.dismiss");
      mediaPromoClose.setAttribute("aria-label", dismissLabel);
      mediaPromoClose.title = dismissLabel;
      mediaPromoClose.addEventListener("click", _dismissAiKeysPromo);
    }

    // Re-render model cards when language changes (dynamic HTML, not data-i18n)
    document.addEventListener("langchange", () => {
      _renderCards();
      _renderMediaRows();
      _loadDefaultAgent();
      const promoClose = document.getElementById("media-promo-close");
      if (promoClose) {
        const dismissLabel = I18n.t("settings.promo.dismiss");
        promoClose.setAttribute("aria-label", dismissLabel);
        promoClose.title = dismissLabel;
      }
    });
  }

  // ── Currency ──────────────────────────────────────────────────────────
  const CURRENCY_STORAGE_KEY = "clacky-currency";
  const EXCHANGE_RATE_STORAGE_KEY = "clacky-exchange-rate";
  const CURRENCY_DEFAULT     = "USD";
  const DEFAULT_EXCHANGE_RATE = 6.7944;

  function _applyCurrency(currency) {
    try { localStorage.setItem(CURRENCY_STORAGE_KEY, currency); } catch (_) {}
    // Update active state on all currency buttons
    document.querySelectorAll("#currency-section .settings-lang-btn").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.currency === currency);
    });
    // Show/hide exchange rate input based on currency
    const exchangeRateSection = document.getElementById("exchange-rate-section");
    if (exchangeRateSection) {
      exchangeRateSection.style.display = currency === "CNY" ? "block" : "none";
    }
    // Dispatch event for billing panel to update
    document.dispatchEvent(new CustomEvent("currencychange", { detail: { currency } }));
  }

  function _getExchangeRate() {
    try {
      const rate = localStorage.getItem(EXCHANGE_RATE_STORAGE_KEY);
      if (rate) {
        const parsed = parseFloat(rate);
        if (!isNaN(parsed) && parsed > 0) return parsed;
      }
    } catch (_) {}
    return DEFAULT_EXCHANGE_RATE;
  }

  function _setExchangeRate(rate) {
    try {
      if (rate && !isNaN(rate) && rate > 0) {
        localStorage.setItem(EXCHANGE_RATE_STORAGE_KEY, rate.toString());
        document.dispatchEvent(new CustomEvent("currencychange"));
      }
    } catch (_) {}
  }

  function _initCurrencyBtns() {
    // Apply saved preference (or default) on page load
    let saved = null;
    try { saved = localStorage.getItem(CURRENCY_STORAGE_KEY); } catch (_) {}
    const current = saved || CURRENCY_DEFAULT;

    // Wire up button clicks
    document.querySelectorAll("#currency-section .settings-lang-btn").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.currency === current);
      btn.addEventListener("click", () => {
        _applyCurrency(btn.dataset.currency);
      });
    });

    // Initialize exchange rate input
    const exchangeRateInput = document.getElementById("settings-exchange-rate");
    const exchangeRateSection = document.getElementById("exchange-rate-section");
    const updateRateBtn = document.getElementById("btn-update-exchange-rate");
    if (exchangeRateInput && exchangeRateSection) {
      // Set initial value
      exchangeRateInput.value = _getExchangeRate();
      // Show/hide based on current currency
      exchangeRateSection.style.display = current === "CNY" ? "block" : "none";
      // Handle input changes
      exchangeRateInput.addEventListener("change", () => {
        const rate = parseFloat(exchangeRateInput.value);
        if (!isNaN(rate) && rate > 0) {
          _setExchangeRate(rate);
        } else {
          exchangeRateInput.value = _getExchangeRate();
        }
      });

      if (updateRateBtn && !updateRateBtn.dataset.bound) {
        updateRateBtn.dataset.bound = "1";
        updateRateBtn.addEventListener("click", () => _updateLatestExchangeRate());
      }
    }
  }

  async function _updateLatestExchangeRate() {
    const input = document.getElementById("settings-exchange-rate");
    const btn = document.getElementById("btn-update-exchange-rate");
    if (!input || !btn) return;

    const label = btn.querySelector("span");
    const originalText = label ? label.textContent : btn.textContent;
    btn.disabled = true;
    if (label) label.textContent = I18n.t("settings.currency.updating");
    else btn.textContent = I18n.t("settings.currency.updating");
    _setExchangeRateStatus("", "");

    try {
      const res = await fetch("/api/exchange-rate?from=USD&to=CNY");
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(I18n.t("settings.currency.updateFailed"));

      const rate = parseFloat(data.rate);
      if (isNaN(rate) || rate <= 0) throw new Error(I18n.t("settings.currency.updateFailed"));

      input.value = rate.toString();
      _setExchangeRate(rate);
      _setExchangeRateStatus(
        I18n.t("settings.currency.updated", { source: data.source || "", date: data.date || "" }),
        "success"
      );
    } catch (e) {
      _setExchangeRateStatus(e.message || I18n.t("settings.currency.updateFailed"), "error");
    } finally {
      btn.disabled = false;
      if (label) label.textContent = originalText || I18n.t("settings.currency.updateLatest");
      else btn.textContent = originalText || I18n.t("settings.currency.updateLatest");
    }
  }

  function _setExchangeRateStatus(message, type) {
    const status = document.getElementById("settings-exchange-rate-status");
    if (!status) return;

    status.textContent = message || "";
    status.classList.toggle("success", type === "success");
    status.classList.toggle("error", type === "error");
  }

  // ── Font Size ──────────────────────────────────────────────────────────
  const FONT_STORAGE_KEY = "clacky-font-size";
  const FONT_DEFAULT     = "medium";

  function _applyFontSize(size) {
    document.documentElement.setAttribute("data-font-size", size);
    try { localStorage.setItem(FONT_STORAGE_KEY, size); } catch (_) {}
    // Update active state on all font-size buttons (if settings panel is open)
    document.querySelectorAll("#font-size-section .settings-lang-btn").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.font === size);
    });
  }

  function _initFontBtns() {
    // Apply saved preference (or default) on page load
    let saved = null;
    try { saved = localStorage.getItem(FONT_STORAGE_KEY); } catch (_) {}
    _applyFontSize(saved || FONT_DEFAULT);

    // Wire up button clicks
    document.querySelectorAll("#font-size-section .settings-lang-btn").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.font === (saved || FONT_DEFAULT));
      btn.addEventListener("click", () => {
        _applyFontSize(btn.dataset.font);
      });
    });
  }

  // ── Accent Color ──────────────────────────────────────────────────────
  const ACCENT_STORAGE_KEY = "clacky-accent-color";
  const ACCENT_DEFAULT     = "#4f46e5";

  function _applyAccentColor(color, { persist = true } = {}) {
    const root = document.documentElement;
    root.style.setProperty("--color-accent-primary",       color);
    root.style.setProperty("--color-accent-hover",         color);
    root.style.setProperty("--color-button-primary",       color);
    root.style.setProperty("--color-button-primary-hover", `color-mix(in srgb, ${color} 82%, #000)`);
    if (persist) {
      try { localStorage.setItem(ACCENT_STORAGE_KEY, color); } catch (_) {}
    }
    document.querySelectorAll("#accent-color-section .settings-accent-swatch").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.color === color);
    });
  }

  function _initAccentColorBtns() {
    let saved = null;
    try { saved = localStorage.getItem(ACCENT_STORAGE_KEY); } catch (_) {}
    _applyAccentColor(saved || ACCENT_DEFAULT, { persist: !!saved });

    document.querySelectorAll("#accent-color-section .settings-accent-swatch").forEach(btn => {
      btn.addEventListener("click", () => _applyAccentColor(btn.dataset.color));
    });
  }

  // ── Background Theme Cards ────────────────────────────────────────────
  function _initBgThemeCards() {
    // Sync initial active state from Theme module.
    const current = Theme.current();
    document.querySelectorAll("#bg-theme-section .settings-bg-theme-card").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.bgTheme === current);
      btn.addEventListener("click", () => {
        Theme.applyBg(btn.dataset.bgTheme);
      });
    });
  }

  // ── QR Code Lightbox ───────────────────────────────────────────────────
  // Sets up click-to-enlarge behaviour for the support QR code.
  // Safe to call multiple times — idempotent via a data attribute guard.
  function _initQrLightbox(qrUrl, label) {
    const btn      = document.getElementById("brand-support-qr-btn");
    const lightbox = document.getElementById("qr-lightbox");
    const backdrop = document.getElementById("qr-lightbox-backdrop");
    const closeBtn = document.getElementById("qr-lightbox-close");
    const lbImg    = document.getElementById("qr-lightbox-img");
    const lbLabel  = document.getElementById("qr-lightbox-label");

    if (!btn || !lightbox) return;
    // Avoid double-binding
    if (btn.dataset.lightboxBound) return;
    btn.dataset.lightboxBound = "1";

    function openLightbox() {
      lbImg.src = qrUrl;
      if (lbLabel && label) lbLabel.textContent = label;
      lightbox.style.display = "";
      document.body.style.overflow = "hidden";
      closeBtn && closeBtn.focus();
    }

    function closeLightbox() {
      lightbox.style.display = "none";
      document.body.style.overflow = "";
      btn.focus();
    }

    btn.addEventListener("click", openLightbox);
    closeBtn  && closeBtn.addEventListener("click", closeLightbox);
    backdrop  && backdrop.addEventListener("click", closeLightbox);

    // Close on Escape key
    document.addEventListener("keydown", e => {
      if (e.key === "Escape" && lightbox.style.display !== "none") closeLightbox();
    });
  }

  return { open, init, loadBrand: _loadBrand, applyAccentColor: _applyAccentColor };
})();
