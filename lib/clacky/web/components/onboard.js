// onboard.js — First-run setup flow
//
// Two distinct phases, now cleanly separated:
//
//   key_setup  → Show the full-screen setup-panel (language + API key).
//                Hard block: nothing works without an API key.
//                On success, automatically launches the /onboard session.
//
//   soul_setup → API key is already configured, SOUL.md is missing.
//                Automatically creates an /onboard session and boots the UI —
//                no blocking panel shown, user lands directly in the session.
//
// The old onboard-panel (with phase-lang / phase-key / phase-soul) is gone.
// setup-panel handles the mandatory first-run setup.
// /onboard skill handles the optional personalisation inside a chat session.

const Onboard = (() => {
  let _providers   = [];
  let _selectedLang = I18n.lang();  // language chosen during setup

  // ── Public API ──────────────────────────────────────────────────────────────

  async function check() {
    try {
      const res  = await fetch("/api/onboard/status");
      const data = await res.json();
      if (!data.needs_onboard) return { needsOnboard: false, phase: null };

      const phase = data.phase;

      if (phase === "key_setup") {
        // Mandatory: show full-screen setup panel, block boot.
        _showSetup();
        return { needsOnboard: true, phase };
      }

      if (phase === "soul_setup") {
        if (window.CLACKY_CHAT_ONLY) return { needsOnboard: false, phase: null };
        // Skip any blocking panel — just auto-launch the /onboard session.
        // If the user already has an onboard session in progress (hash has a
        // session id), restore it instead of creating a duplicate.
        if (window.location.hash.includes("session/")) {
          return { needsOnboard: false, phase: null };
        }
        await _launchOnboardSession();
        return { needsOnboard: true, phase };
      }

      return { needsOnboard: false, phase: null };
    } catch (_) {
      return { needsOnboard: false, phase: null };
    }
  }

  // ── Setup panel (key_setup) ─────────────────────────────────────────────────

  function _showSetup() {
    document.body.classList.add("setup-mode");
    Router.navigate("setup");
    Sessions.renderList();

    _selectedLang = I18n.lang();
    _bindLangStep();
  }

  // Step 1 — language selection
  function _bindLangStep() {
    const btnEn   = $("setup-btn-lang-en");
    const btnZh   = $("setup-btn-lang-zh");
    const btnNext = $("setup-btn-lang-next");

    _updateLangBtns(_selectedLang);

    btnEn.addEventListener("click", () => {
      _selectedLang = "en";
      I18n.setLang("en");
      _updateLangBtns("en");
    });

    btnZh.addEventListener("click", () => {
      _selectedLang = "zh";
      I18n.setLang("zh");
      _updateLangBtns("zh");
    });

    btnNext.addEventListener("click", async () => {
      _showSetupStep("key");
      await _loadProviders();
      _bindKeyStep();
      // Nudge: focus the provider trigger so the user knows step 1 is "pick
      // a provider". `tabindex="0"` on the trigger makes it focusable; the
      // .open class is NOT toggled, so the dropdown stays closed — we just
      // get the accent-color border via `.custom-select-trigger:focus`.
      const trigger = $("setup-provider-wrapper")?.querySelector(".custom-select-trigger");
      if (trigger) trigger.focus({ preventScroll: true });
    });
  }

  function _updateLangBtns(lang) {
    const btnEn   = $("setup-btn-lang-en");
    const btnZh   = $("setup-btn-lang-zh");
    const nextLabel = $("setup-btn-lang-next-label");
    if (!btnEn || !btnZh) return;
    btnEn.classList.toggle("active", lang === "en");
    btnZh.classList.toggle("active", lang === "zh");
    if (nextLabel) nextLabel.textContent = lang === "zh" ? "继续" : "Continue";
  }

  function _showSetupStep(step) {
    $("setup-phase-lang").style.display = step === "lang" ? "" : "none";
    $("setup-phase-key").style.display  = step === "key"  ? "" : "none";
    $("setup-dot-1").className = "setup-step" + (step === "lang" ? " active" : " done");
    $("setup-dot-2").className = "setup-step" + (step === "key"  ? " active" : "");
    if (step === "key") {
      $("setup-device-block").style.display   = "";
      $("setup-manual-toggle").style.display  = "";
      $("setup-manual-section").style.display = "none";
    }
  }

  // Step 2 — API key setup
  // Guard: providers are loaded only once; dropdown is bound only once.
  let _providersLoaded = false;
  let _dropdownBound   = false;

  async function _loadProviders() {
    // Fetch providers only once; on Back→Next, re-render from cache.
    if (!_providersLoaded) {
      try {
        const res  = await fetch("/api/providers");
        const data = await res.json();
        _providers = data.providers || [];
        _providersLoaded = true;
      } catch (_) { /* ignore */ }
    }

    // Always re-render options (dropdown is cleared on each visit to Step 2)
    _renderProviderOptions();
    // Bind event listeners only once (delegation-based, safe to skip on re-entry)
    _bindCustomDropdown();
  }

  function _renderProviderOptions() {
    const dropdown = $("setup-provider-dropdown");
    // Clear any previously rendered options before re-rendering
    dropdown.innerHTML = "";

    // Insert placeholder option first
    const placeholder = document.createElement("div");
    placeholder.className    = "custom-select-option";
    placeholder.dataset.value = "";
    placeholder.dataset.i18n  = "onboard.key.provider.placeholder";
    placeholder.textContent   = I18n.t("onboard.key.provider.placeholder");
    dropdown.appendChild(placeholder);

    _providers.forEach(p => {
      // Prefer i18n key (localised); fall back to shipped English `name`.
      const translated  = p.name_key ? I18n.t(p.name_key) : null;
      const displayName = (translated && translated !== p.name_key) ? translated : p.name;

      const opt = document.createElement("div");
      opt.className     = "custom-select-option";
      opt.dataset.value = p.id;
      opt.dataset.label = displayName;
      if (p.id === "openclacky") {
        const nameSpan = document.createElement("span");
        nameSpan.textContent = displayName;
        opt.innerHTML = nameSpan.outerHTML + ` <span class="provider-badge-recommended" data-tooltip-pos="right" data-tooltip-wide data-tooltip="${I18n.t("provider.recommended.tooltip")}">${I18n.t("provider.recommended")}</span>`;
      } else {
        opt.textContent = displayName;
      }
      dropdown.appendChild(opt);
    });

    // Always append "Custom" as the last option
    const custom = document.createElement("div");
    custom.className     = "custom-select-option";
    custom.dataset.value = "__custom__";
    custom.dataset.i18n  = "onboard.provider.custom";
    custom.textContent   = I18n.t("onboard.provider.custom");
    dropdown.appendChild(custom);
  }

  // ── Populate model dropdown options for the onboard combobox ──────────────

  function _updateSetupModelDropdown(models) {
    const dd = $("setup-model-dropdown");
    if (!dd) return;
    dd.innerHTML = "";
    if (!models || models.length === 0) return;
    models.forEach(m => {
      const opt = document.createElement("div");
      opt.className   = "model-dropdown-option";
      opt.dataset.value = m;
      opt.textContent   = m;
      opt.addEventListener("click", (e) => {
        e.stopPropagation();
        $("setup-model").value = m;
        dd.style.display = "none";
      });
      dd.appendChild(opt);
    });
  }

  // ── Populate Base URL dropdown options from preset.endpoint_variants ──────
  // Mirrors settings.js _renderBaseUrlDropdown but for the single-shot
  // onboarding combobox. Called whenever the provider changes so the dropdown
  // reflects the currently selected preset (empty for Custom / presets with
  // no variants — button stays inert in that case).
  function _updateSetupBaseUrlDropdown(preset) {
    const dd = $("setup-base-url-dropdown");
    if (!dd) return;
    dd.innerHTML = "";

    const variants = preset && Array.isArray(preset.endpoint_variants)
      ? preset.endpoint_variants
      : [];

    if (variants.length === 0) {
      // Leave dd empty; the dropdown-btn still toggles but shows a no-variant
      // hint to signal "this provider has only one endpoint".
      const empty = document.createElement("div");
      empty.className   = "model-dropdown-empty";
      empty.textContent = I18n.t("settings.models.baseurl.noVariants");
      dd.appendChild(empty);
      return;
    }

    variants.forEach(v => {
      // Prefer i18n key (localised per UI language); fall back to literal
      // `label` (shipped English copy) then base_url for safety.
      const translated = v.label_key ? I18n.t(v.label_key) : null;
      const labelText  = (translated && translated !== v.label_key) ? translated : (v.label || v.base_url);

      const opt = document.createElement("div");
      opt.className     = "model-dropdown-option base-url-dropdown-option";
      opt.dataset.value = v.base_url;

      const lbl = document.createElement("div");
      lbl.className   = "base-url-dropdown-label";
      lbl.textContent = labelText;

      const url = document.createElement("div");
      url.className   = "base-url-dropdown-url";
      url.textContent = v.base_url;

      opt.appendChild(lbl);
      opt.appendChild(url);

      opt.addEventListener("click", (e) => {
        e.stopPropagation();
        $("setup-base-url").value = v.base_url;
        dd.style.display = "none";
      });
      dd.appendChild(opt);
    });
  }

  function _bindCustomDropdown() {
    if (_dropdownBound) return; // listeners already attached
    _dropdownBound = true;

    const wrapper = $("setup-provider-wrapper");
    CustomSelect.init({
      trigger: wrapper.querySelector(".custom-select-trigger"),
      dropdown: wrapper.querySelector(".custom-select-dropdown"),
      onSelect: function (value) {
        const getApiKeyLink = $("setup-get-apikey-link");
        _setupProviderId = value === "__custom__" ? "" : value;

        if (value === "__custom__") {
          // Custom: clear presets so the user can fill in their own values
          $("setup-model").value    = "";
          $("setup-base-url").value = "";
          _updateSetupModelDropdown([]);
          _updateSetupBaseUrlDropdown(null);
          if (getApiKeyLink) getApiKeyLink.style.display = "none";
        } else if (value) {
          const preset = _providers.find(p => p.id === value);
          if (preset) {
            // A provider with a subscription endpoint offers both ways in;
            // signing in is the lighter path, so it starts there.
            _authTab = preset.oauth_connection ? "subscription" : "key";
            _applyAuthTabValues(preset);
            // Show "how to get" link if provider has a website_url
            if (getApiKeyLink && preset.website_url) {
              getApiKeyLink.href         = preset.website_url;
              getApiKeyLink.style.display = "";
            } else if (getApiKeyLink) {
              getApiKeyLink.style.display = "none";
            }
          }
        } else {
          if (getApiKeyLink) getApiKeyLink.style.display = "none";
        }

        _oauthReset();
        _syncAuthTabs();
        _syncOAuthPanel();
      }
    });
  }

  // ── Subscription login (device code) ──────────────────────────────────────
  // Providers that declare an oauth_connection can be linked by signing in to
  // the account instead of pasting a key. Onboarding has to offer it: a
  // subscriber has no key to paste, and this screen blocks everything behind
  // one.

  let _setupProviderId = "";
  let _authTab         = "key";      // subscription | key
  let _oauthState      = "idle";     // idle | checking | pending | connected | nokey
  let _oauthFlow       = null;       // { flow_id, verification_uri_complete, interval }
  let _oauthTimer      = null;

  const OAUTH_ICON_LOGIN = '<svg class="model-oauth-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M15 3h4a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-4"/><polyline points="10 17 15 12 10 7"/><line x1="15" y1="12" x2="3" y2="12"/></svg>';
  const OAUTH_ICON_MONITOR = '<svg class="model-oauth-icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="3" width="20" height="14" rx="2" ry="2"/><line x1="8" y1="21" x2="16" y2="21"/><line x1="12" y1="17" x2="12" y2="21"/></svg>';
  const OAUTH_ICON_INFO = '<svg class="model-oauth-icon model-oauth-icon-warn" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><line x1="12" y1="11" x2="12" y2="16"/><line x1="12" y1="8" x2="12.01" y2="8"/></svg>';
  const OAUTH_ICON_OK = '<span class="model-oauth-badge-ok"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"><polyline points="20 6 9 17 4 12"/></svg></span>';

  function _oauthCapableProvider() {
    if (!_setupProviderId) return null;
    const provider = _providers.find(p => p.id === _setupProviderId);
    return provider && provider.oauth_connection ? provider : null;
  }

  function _oauthProvider() {
    const provider = _oauthCapableProvider();
    return provider && _authTab === "subscription" ? provider : null;
  }

  function _applyAuthTabValues(preset) {
    if (!preset) return;
    const conn  = preset.oauth_connection;
    const onSub = _authTab === "subscription" && !!conn;
    $("setup-model").value    = onSub ? (conn.default_model || "") : (preset.default_model || "");
    $("setup-base-url").value = onSub ? (conn.base_url || "")      : (preset.base_url || "");
    _updateSetupModelDropdown(onSub ? (conn.models || []) : (preset.models || []));
    // Subscription mode has a single fixed endpoint — nothing to pick from.
    _updateSetupBaseUrlDropdown(onSub ? null : preset);
  }

  function _syncAuthTabs() {
    const tabs = $("setup-auth-tabs");
    if (!tabs) return;
    const provider = _oauthCapableProvider();
    tabs.style.display = provider ? "" : "none";
    if (!provider) return;
    tabs.querySelectorAll("[data-auth-tab]").forEach(btn => {
      btn.classList.toggle("active", btn.dataset.authTab === _authTab);
    });
  }

  // Subscription mode replaces the whole connection triple with the one the
  // account endpoint uses, so the form never shows a field it will not save.
  function _syncOAuthPanel() {
    const panel    = $("setup-oauth-panel");
    const provider = _oauthProvider();
    const fields   = ["setup-model-field", "setup-base-url-field", "setup-api-key-field", "setup-docs-hint"];

    fields.forEach(id => {
      const el = $(id);
      if (el) el.style.display = provider ? "none" : "";
    });

    if (!panel) return;
    if (!provider) {
      panel.style.display = "none";
      panel.innerHTML = "";
      _oauthReset();
      _syncSaveButton();
      return;
    }
    panel.style.display = "";
    _oauthLoad(provider);
  }

  function _setAuthTab(tab) {
    const provider = _oauthCapableProvider();
    if (!provider || _authTab === tab) return;
    _authTab = tab;
    // A half-finished flow belongs to the tab being left.
    _oauthReset();
    _applyAuthTabValues(provider);
    _syncAuthTabs();
    _syncOAuthPanel();
    _setResult(null, "");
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
      // The verification URL carries the code, and the authorize page only
      // asks which account to grant — showing a code it never displays would
      // send the user hunting for something that is not there.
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
    const panel = $("setup-oauth-panel");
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

    _syncSaveButton();
  }

  function _providerDisplayName(provider) {
    const translated = provider.name_key ? I18n.t(provider.name_key) : null;
    return (translated && translated !== provider.name_key) ? translated : provider.name;
  }

  // A row whose account is not linked yet has no credential at all, so saving
  // would come back 422. "nokey" is not blocked: a signed-in account without
  // a subscription can be saved and starts working once it subscribes.
  function _oauthSaveBlocked() {
    if (!_oauthProvider()) return false;
    return _oauthState === "idle" || _oauthState === "checking" || _oauthState === "pending";
  }

  function _syncSaveButton() {
    const btn   = $("setup-btn-test");
    const label = $("setup-btn-test-label");
    if (!btn) return;
    const onSub = !!_oauthProvider();
    btn.disabled = _oauthSaveBlocked();
    if (label) label.textContent = I18n.t(onSub ? "onboard.key.btn.subscribe" : "onboard.key.btn.test");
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
      _setResult(false, (data && data.error) || I18n.t("settings.models.failed"));
      return;
    }

    _oauthFlow  = data;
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

    if (data.status === "expired" || data.status === "error") {
      _oauthReset();
      _renderOAuthPanel();
      _setResult(false, data.error || I18n.t("settings.models.failed"));
      return;
    }

    if (data.interval && _oauthFlow) _oauthFlow.interval = data.interval;
    _oauthSchedulePoll(provider);
  }

  // Guard: key-step listeners are attached only once
  let _keyStepBound = false;

  function _bindKeyStep() {
    if (_keyStepBound) return;
    _keyStepBound = true;

    // Toggle key visibility
    const toggleBtn  = $("setup-toggle-key");
    const keyInput   = $("setup-api-key");
    const eyeIcon    = toggleBtn.querySelector("svg");

    toggleBtn.addEventListener("click", () => {
      const isPassword = keyInput.type === "password";
      keyInput.type = isPassword ? "text" : "password";
      eyeIcon.innerHTML = isPassword
        ? `<path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M13.875 18.825A10.05 10.05 0 0112 19c-4.478 0-8.268-2.943-9.543-7a9.97 9.97 0 011.563-3.029m5.858.908a3 3 0 114.243 4.243M9.878 9.878l4.242 4.242M9.88 9.88l-3.29-3.29m7.532 7.532l3.29 3.29M3 3l3.59 3.59m0 0A9.953 9.953 0 0112 5c4.478 0 8.268 2.943 9.543 7a10.025 10.025 0 01-4.132 5.411m0 0L21 21"></path>`
        : `<path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M15 12a3 3 0 11-6 0 3 3 0 016 0z"></path><path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M2.458 12C3.732 7.943 7.523 5 12 5c4.478 0 8.268 2.943 9.542 7-1.274 4.057-5.064 7-9.542 7-4.477 0-8.268-2.943-9.542-7z"></path>`;
    });

    // ── Model combobox dropdown ───────────────────────────────────────────────
    const modelDropdownBtn = $("setup-model-dropdown-btn");
    const modelDropdown    = $("setup-model-dropdown");
    const modelInput       = $("setup-model");

    modelDropdownBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const isOpen = modelDropdown.style.display === "block";
      // Close sibling dropdown to avoid overlap.
      $("setup-base-url-dropdown").style.display = "none";
      modelDropdown.style.display = isOpen ? "none" : "block";
    });

    // ── Base URL combobox dropdown ────────────────────────────────────────────
    // Shows preset.endpoint_variants (e.g. GLM mainland vs Z.ai international).
    // Rendering is driven by the currently selected provider — see the
    // provider custom-select handler above, which calls
    // _updateSetupBaseUrlDropdown(preset) on every switch.
    const baseUrlDropdownBtn = $("setup-base-url-dropdown-btn");
    const baseUrlDropdown    = $("setup-base-url-dropdown");

    baseUrlDropdownBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      const isOpen = baseUrlDropdown.style.display === "block";
      // Close sibling dropdown (model combobox) to avoid overlap.
      modelDropdown.style.display = "none";
      baseUrlDropdown.style.display = isOpen ? "none" : "block";
    });

    document.addEventListener("click", () => {
      modelDropdown.style.display   = "none";
      baseUrlDropdown.style.display = "none";
    });

    $("setup-btn-test").addEventListener("click", _testAndSave);

    $("setup-auth-tabs").addEventListener("click", (e) => {
      const btn = e.target.closest("[data-auth-tab]");
      if (btn) _setAuthTab(btn.dataset.authTab);
    });

    $("setup-manual-toggle").addEventListener("click", () => {
      $("setup-device-block").style.display  = "none";
      $("setup-manual-toggle").style.display = "none";
      $("setup-manual-section").style.display = "";
    });

    $("setup-btn-back").addEventListener("click", () => {
      if ($("setup-manual-section").style.display !== "none") {
        // Collapse the manual section back to the device card
        $("setup-device-block").style.display  = "";
        $("setup-manual-toggle").style.display = "";
        $("setup-manual-section").style.display = "none";
      } else {
        _oauthReset();
        _showSetupStep("lang");
      }
    });

    _bindDeviceStep();
  }

  // ── Device-authorization login (primary onboarding path) ──────────────────
  let _devicePolling = false;

  function _bindDeviceStep() {
    const btn = $("setup-btn-device-login");
    if (btn) btn.addEventListener("click", _startDeviceLogin);

    const cancel = $("setup-device-cancel");
    if (cancel) cancel.addEventListener("click", () => {
      _devicePolling = false;
      _showDevicePending(false);
    });

    const continueBtn = $("setup-btn-device-continue");
    if (continueBtn) continueBtn.addEventListener("click", () => {
      _launchOnboardSession();
    });
  }

  function _showDevicePending(on) {
    const pending = $("setup-device-pending");
    const card    = $("setup-device-card");
    if (pending) pending.style.display = on ? "" : "none";
    if (card)    card.style.display    = on ? "none" : "";
  }

  function _showDeviceSuccess(model) {
    const pending = $("setup-device-pending");
    const card    = $("setup-device-card");
    const success = $("setup-device-success");
    const modelEl = $("setup-device-success-model");
    if (pending) pending.style.display = "none";
    if (card)    card.style.display    = "none";
    if (success) success.style.display = "";
    if (modelEl && model) modelEl.textContent = model;
  }

  function _setDeviceError(msg) {
    const el = $("setup-device-error");
    if (!el) return;
    el.textContent = msg || "";
    el.className   = "setup-test-result" + (msg ? " result-fail" : "");
  }

  // Platform returns raw RFC 8628 codes (access_denied / expired_token); never
  // surface those to users — map the status to a translated sentence instead.
  function _deviceErrorText(status) {
    switch (status) {
      case "denied":   return I18n.t("onboard.device.error.denied");
      case "expired":
      case "consumed": return I18n.t("onboard.device.error.expired");
      default:         return I18n.t("onboard.device.error.failed");
    }
  }

  async function _startDeviceLogin() {
    _setDeviceError("");

    const w = window.open("about:blank", "_blank");

    let data;
    try {
      const res = await fetch("/api/onboard/device/start", { method: "POST" });
      data = await res.json();
    } catch (_) {
      data = null;
    }

    if (!data || !data.ok) {
      if (w && !w.closed) w.close();
      _setDeviceError(I18n.t("onboard.device.error.startFailed"));
      return;
    }

    const url = data.verification_uri_complete || data.verification_uri;
    const link = $("setup-device-link");
    if (link && url) link.href = url;

    _showDevicePending(true);
    if (w && !w.closed) {
      w.location.href = url;
    } else {
      window.open(url, "_blank");
    }

    _devicePolling = true;
    _pollDevice(data.device_code, (data.interval || 5) * 1000);
  }

  async function _pollDevice(deviceCode, intervalMs) {
    while (_devicePolling) {
      await new Promise(r => setTimeout(r, intervalMs));
      if (!_devicePolling) return;

      let data;
      try {
        const res = await fetch("/api/onboard/device/poll", {
          method:  "POST",
          headers: { "Content-Type": "application/json" },
          body:    JSON.stringify({ device_code: deviceCode })
        });
        data = await res.json();
      } catch (_) {
        continue; // transient network error — keep polling
      }

      if (data.status === "approved") {
        _devicePolling = false;
        _showDeviceSuccess(data.default_model);
        return;
      }
      if (data.status === "pending") continue;

      // denied / expired / consumed / error
      _devicePolling = false;
      _showDevicePending(false);
      _setDeviceError(_deviceErrorText(data.status));
      return;
    }
  }

  async function _testAndSave() {
    const oauthProvider = _oauthProvider();
    if (oauthProvider) { await _saveSubscription(oauthProvider); return; }

    const btn     = $("setup-btn-test");
    const label   = $("setup-btn-test-label");
    const model   = $("setup-model").value.trim();
    const baseUrl = $("setup-base-url").value.trim();
    const apiKey  = $("setup-api-key").value.trim();

    if (!model || !baseUrl || !apiKey) {
      _setResult(false, I18n.t("onboard.key.fillAll"));
      return;
    }

    btn.disabled    = true;
    label.textContent = I18n.t("onboard.key.testing");
    _setResult(null, "");

    // Step 1: test connection
    const testResult = await ModelTester.testConnection({
      model, base_url: baseUrl, api_key: apiKey, index: 0
    });

    if (!testResult.ok) {
      _setResult(false, testResult.message || I18n.t("onboard.key.failed"));
      btn.disabled    = false;
      label.textContent = I18n.t("onboard.key.btn.test");
      return;
    }

    let effectiveBaseUrl = testResult.base_url;
    if (testResult.rewrote) {
      const baseInput = document.getElementById("setup-base-url");
      if (baseInput) baseInput.value = effectiveBaseUrl;
    }

    // Step 2: save config
    label.textContent = I18n.t("onboard.key.saving");
    const saveResult = await ModelTester.saveModel({
      type: "default", model, base_url: effectiveBaseUrl, api_key: apiKey
    });
    if (!saveResult.ok) {
      _setResult(false, saveResult.error || I18n.t("onboard.key.saveFailed"));
      btn.disabled    = false;
      label.textContent = I18n.t("onboard.key.btn.test");
      return;
    }

    // Success — show brief feedback then auto-launch /onboard session
    _setResult(true, I18n.t("onboard.key.connected"));
    setTimeout(() => _launchOnboardSession(), 600);
  }

  // A subscription row stores no key, so there is nothing to test: the account
  // probe already proved the credential works. Persisting it is the whole step.
  async function _saveSubscription(provider) {
    const btn   = $("setup-btn-test");
    const label = $("setup-btn-test-label");
    const conn  = provider.oauth_connection;

    if (_oauthSaveBlocked()) {
      _setResult(false, I18n.t("onboard.key.oauth.notConnected"));
      return;
    }

    btn.disabled      = true;
    label.textContent = I18n.t("onboard.key.saving");
    _setResult(null, "");

    const saveResult = await ModelTester.saveModel({
      type:             "default",
      model:            conn.default_model,
      base_url:         conn.base_url,
      api_key:          "",
      oauth:            true,
      provider_id:      provider.id,
      anthropic_format: conn.api === "anthropic-messages"
    });

    if (!saveResult.ok) {
      _setResult(false, saveResult.error || I18n.t("onboard.key.saveFailed"));
      btn.disabled = false;
      _syncSaveButton();
      return;
    }

    _setResult(true, I18n.t("onboard.key.connected"));
    setTimeout(() => _launchOnboardSession(), 600);
  }

  function _setResult(ok, msg) {
    const el = $("setup-test-result");
    if (!el) return;
    if (ok === null) { el.textContent = ""; el.className = "setup-test-result"; return; }
    el.textContent = msg;
    el.className   = "setup-test-result " + (ok ? "result-ok" : "result-fail");
  }

  // ── /onboard session launcher ───────────────────────────────────────────────

  // Create a dedicated session and send the /onboard slash command.
  // Called after key_setup succeeds AND on soul_setup phase (auto, no panel shown).
  async function _launchOnboardSession() {
    try {
      await _complete();
      await Sessions.startWith(`/onboard lang:${_selectedLang}`, { name: "Onboard", source: "setup" });
      _bootUI();
    } catch (_) {
      // Fallback: just boot normally if session creation fails
      _bootUI();
    }
  }

  // POST /api/onboard/complete — persists config, creates default session if missing.
  async function _complete() {
    try {
      const res = await fetch("/api/onboard/complete", { method: "POST" });
      return await res.json();
    } catch (_) { return null; }
  }

  // Boot the normal UI (WS + sessions sidebar + tasks + skills).
  function _bootUI() {
    document.body.classList.remove("setup-mode");
    if (window.CLACKY_CHAT_ONLY) {
      WS.connect();
      window.startChatOnlySession && window.startChatOnlySession();
      return;
    }
    SkillAC.init();
    WS.connect();
    Tasks.load();
    Skills.load();
  }

  return { check, startSoulSession: _launchOnboardSession };
})();
