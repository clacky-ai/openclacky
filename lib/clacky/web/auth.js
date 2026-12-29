const Auth = (() => {
  // ── Constants ──────────────────────────────────────────────────────────
  const COOKIE_NAME      = 'clacky_access_key';
  const STORAGE_KEY      = 'clacky-access-key';
  const PROBE_ENDPOINT   = '/api/sessions?limit=1';

  const PROBE = Object.freeze({
    OK:           'ok',
    UNAUTHORIZED: 'unauthorized',
    LOCKED:       'locked',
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
  // Resolves { state, remaining?, retryAfter? }. `remaining` is how many wrong
  // attempts the server still accepts from this client, `retryAfter` the
  // lockout countdown in seconds. A rejected key and a lockout are different
  // states: only the former is worth retrying right away, and neither may be
  // mistaken for a server hiccup that lets the app boot without a key.
  async function _probe() {
    try {
      const r = await fetch(PROBE_ENDPOINT);
      if (r.ok) return { state: PROBE.OK };
      const body = await _readJson(r);
      if (r.status === 401) {
        return { state: PROBE.UNAUTHORIZED, remaining: body && body.remaining_attempts };
      }
      if (r.status === 429) {
        const header = r.headers && r.headers.get ? r.headers.get('Retry-After') : null;
        return { state: PROBE.LOCKED, retryAfter: (body && body.retry_after) ?? header };
      }
      return { state: PROBE.SERVER_ERR };
    } catch {
      return { state: PROBE.NETWORK_ERR };
    }
  }

  // Failure details ride along in the probe body; a body we cannot parse must
  // not downgrade a real 401/429 into an unknown state.
  async function _readJson(r) {
    try { return await r.json(); } catch { return null; }
  }

  // ── Messaging ──────────────────────────────────────────────────────────
  function _t(key, vars) {
    return (typeof I18n !== 'undefined') ? I18n.t(key, vars) : key;
  }

  // Lockout copy carries the countdown when the server reported one, and a
  // generic "try later" when it did not (e.g. a proxy answering 429 itself).
  function _lockoutMessage(retryAfter) {
    const seconds = Math.ceil(Number(retryAfter));
    return seconds > 0 ? _t('auth.rateLimited', { seconds: seconds })
                       : _t('auth.rateLimitedBrief');
  }

  // ── Prompt helper ──────────────────────────────────────────────────────
  // Resolves { key, outcome } where outcome is 'ok' | 'transient' | null.
  // The dialog validates the key in place: a wrong key renders an error under
  // the field and keeps the dialog open, instead of closing and re-asking with
  // an empty input the user cannot tell apart from a fresh attempt. It also
  // never resolves while the client is locked out — the countdown stays on
  // screen so the user retries in place once the ban expires.
  async function _askUserForKey(initialError) {
    const message = _t('auth.accessKeyRequired');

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
        error: initialError,
        validate: async (candidate) => {
          if (!candidate) return _t('auth.accessKeyEmpty');

          Cookie.set(candidate);                   // cookie must carry the key to probe
          const result = await _probe();

          if (result.state === PROBE.OK) {
            outcome = 'ok';
            return null;
          }
          if (result.state === PROBE.LOCKED) {
            Cookie.clear();                        // a banned client cannot verify anything
            return _lockoutMessage(result.retryAfter);
          }
          if (result.state !== PROBE.UNAUTHORIZED) {
            outcome = 'transient';                 // server/network hiccup — don't block
            return null;
          }
          Cookie.clear();                          // wrong key → explain and stay open
          return result.remaining != null
            ? _t('auth.accessKeyInvalidLeft', { count: result.remaining })
            : _t('auth.accessKeyInvalid');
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

    if (result.state === PROBE.OK) {
      _authPassed = true;
      return true;
    }

    if (result.state === PROBE.UNAUTHORIZED) {
      Cookie.clear();
      localStorage.removeItem(STORAGE_KEY);
      return _promptAndRetry();
    }

    // Locked out: ask for the key anyway. Booting here would render an empty
    // shell — every API call answers 429 — with no way back in but a reload.
    if (result.state === PROBE.LOCKED) {
      return _promptAndRetry(_lockoutMessage(result.retryAfter));
    }

    // Server/network error — let app proceed
    _authPassed = true;
    return true;
  }

  async function _promptAndRetry(initialError) {
    const { key, outcome } = await _askUserForKey(initialError);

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
      if (result.state === PROBE.OK) {
        localStorage.setItem(STORAGE_KEY, key);
        _authPassed = true;
        return true;
      }
      if (result.state !== PROBE.UNAUTHORIZED && result.state !== PROBE.LOCKED) {
        _authPassed = true;
        return true;
      }
    }

    _authPassed = false;
    return false;
  }

  // ── Chat-only admin unlock ─────────────────────────────────────────────
  // Chat-only visitors never need a key; reaching an admin route asks for one
  // here. The server stores it in a cookie on success, so the caller only has
  // to reload. Resolves true once the key is accepted.
  async function chatOnlyUnlock() {
    const el = document.getElementById('prompt-modal-input');
    if (el) el.type = 'password';

    try {
      if (!(typeof Modal !== 'undefined' && Modal.prompt)) {
        const raw = prompt(_t('auth.accessKeyRequired'));
        if (!raw) return false;
        const r = await fetch('/api/chat_only/unlock', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ key: raw.trim() }),
        });
        return r.ok;
      }

      let outcome = null;
      await Modal.prompt(_t('auth.accessKeyRequired'), '', {
        cancelable: true,
        validate: async (candidate) => {
          if (!candidate) return _t('auth.accessKeyEmpty');
          try {
            const r = await fetch('/api/chat_only/unlock', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ key: candidate }),
            });
            if (r.ok) {
              outcome = 'ok';
              return null;
            }
            const body = await _readJson(r);
            if (r.status === 429) return _lockoutMessage(body && body.retry_after);
            if (r.status === 401) {
              return body && body.remaining_attempts != null
                ? _t('auth.accessKeyInvalidLeft', { count: body.remaining_attempts })
                : _t('auth.accessKeyInvalid');
            }
            outcome = 'transient';
            return null;
          } catch {
            outcome = 'transient';
            return null;
          }
        },
      });
      return outcome === 'ok';
    } finally {
      if (el) el.type = 'text';
    }
  }

  // ── Public API (compatible with the original ws.js/app.js usage) ───────
  function check() {
    if (!_authCheckPromise) _authCheckPromise = _doCheck();
    return _authCheckPromise;
  }

  return {
    check,
    chatOnlyUnlock,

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
