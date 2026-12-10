const Auth = (() => {
  // ── Constants ──────────────────────────────────────────────────────────
  const COOKIE_NAME      = 'clacky_access_key';
  const STORAGE_KEY      = 'clacky-access-key';
  const PROBE_ENDPOINT   = '/api/sessions?limit=1';

  const PROBE = Object.freeze({
    OK:           'ok',
    UNAUTHORIZED: 'unauthorized',
    SERVER_ERR:   'server_error',
    NETWORK_ERR:  'network_error',
  });

  // ── Module state ───────────────────────────────────────────────────────
  let _authCheckPromise = null;
  let _authPassed       = false;

  // ── Storage helpers ────────────────────────────────────────────────────
  const Cookie = {
    set(key) {
      const secure = location.protocol === 'https:' ? '; Secure' : '';
      document.cookie =
        `${COOKIE_NAME}=${encodeURIComponent(key)}; path=/; SameSite=Strict${secure}`;
    },
    clear() {
      document.cookie =
        `${COOKIE_NAME}=; path=/; max-age=0; SameSite=Strict`;
    },
  };

  function _getStoredKey() {
    return (
      localStorage.getItem(STORAGE_KEY) ||
      new URLSearchParams(location.search).get('access_key') ||
      null
    );
  }

  // ── Auth probe ─────────────────────────────────────────────────────────
  async function _probe() {
    try {
      const r = await fetch(PROBE_ENDPOINT);
      if (r.ok)             return PROBE.OK;
      if (r.status === 401) return PROBE.UNAUTHORIZED;
      return PROBE.SERVER_ERR;
    } catch {
      return PROBE.NETWORK_ERR;
    }
  }

  // ── Prompt helper ──────────────────────────────────────────────────────
  // Resolves { key, outcome } where outcome is 'ok' | 'transient' | null.
  // The dialog validates the key in place: a wrong key renders an error under
  // the field and keeps the dialog open, instead of closing and re-asking with
  // an empty input the user cannot tell apart from a fresh attempt.
  async function _askUserForKey() {
    const t = (key) => (typeof I18n !== 'undefined') ? I18n.t(key) : key;
    const message = t('auth.accessKeyRequired');

    const el = document.getElementById('prompt-modal-input');
    if (el) el.type = 'password';

    try {
      if (!(typeof Modal !== 'undefined' && Modal.prompt)) {
        const raw = prompt(message);
        return { key: raw ? raw.trim() || null : null, outcome: null };
      }

      let outcome = null;
      const key = await Modal.prompt(message, '', {
        cancelable: false,
        validate: async (candidate) => {
          if (!candidate) return t('auth.accessKeyEmpty');

          Cookie.set(candidate);                   // cookie must carry the key to probe
          const result = await _probe();

          if (result === PROBE.OK) {
            outcome = 'ok';
            return null;
          }
          if (result !== PROBE.UNAUTHORIZED) {
            outcome = 'transient';                 // server/network hiccup — don't block
            return null;
          }
          Cookie.clear();                          // wrong key → explain and stay open
          return t('auth.accessKeyInvalid');
        },
      });
      return { key, outcome };
    } finally {
      if (el) el.type = 'text';
    }
  }

  // ── Core flow ──────────────────────────────────────────────────────────
  async function _doCheck() {
    const existing = _getStoredKey();
    if (existing) Cookie.set(existing);       // seed cookie before probe

    const result = await _probe();

    if (result === PROBE.OK) {
      _authPassed = true;
      return true;
    }

    if (result === PROBE.UNAUTHORIZED) {
      Cookie.clear();
      localStorage.removeItem(STORAGE_KEY);
      return _promptAndRetry();
    }

    // Server/network error — let app proceed
    _authPassed = true;
    return true;
  }

  async function _promptAndRetry() {
    const { key, outcome } = await _askUserForKey();

    if (outcome === 'ok') {
      localStorage.setItem(STORAGE_KEY, key);     // persist only after success
      _authPassed = true;
      return true;
    }

    if (outcome === 'transient') {
      _authPassed = true;
      return true;
    }

    // Native-prompt fallback has no validator, so probe what it returned.
    if (key) {
      Cookie.set(key);
      const result = await _probe();
      Cookie.clear();
      if (result === PROBE.OK) {
        localStorage.setItem(STORAGE_KEY, key);
        _authPassed = true;
        return true;
      }
      if (result !== PROBE.UNAUTHORIZED) {
        _authPassed = true;
        return true;
      }
    }

    _authPassed = false;
    return false;
  }

  // ── Public API (compatible with the original ws.js/app.js usage) ───────
  function check() {
    if (!_authCheckPromise) _authCheckPromise = _doCheck();
    return _authCheckPromise;
  }

  return {
    check,

    // Returns an Authorization header object, or {} if no key present.
    getHeaders() {
      const k = _getStoredKey();
      return k ? { Authorization: `Bearer ${k}` } : {};
    },

    // Returns the raw key (or null). Used by ws.js for WebSocket URLs.
    getKey: _getStoredKey,

    // Clears auth state so check() will re-probe on next call.
    reset() {
      _authCheckPromise = null;
      _authPassed       = false;
    },

    // Read-only getter: `Auth.passed` (not a function call).
    get passed() { return _authPassed; },
  };
})();

Clacky.Auth = Auth;
