// ── ModelOAuth · store — provider subscription login (device code) ─────────
//
// Network layer for the settings modal's "sign in with your account" panel:
// open a device flow, poll it until the user approves in the browser, ask
// whether the account actually holds a subscription, and log out.
//
// Tokens never travel through the browser — the server keeps them in
// ~/.clacky/oauth and only reports state.
//
// Depends on: Clacky.ext.
// ───────────────────────────────────────────────────────────────────────────

window.ModelOAuth = (function () {
  function _emit(event, payload) {
    if (window.Clacky && Clacky.ext) Clacky.ext.emit(event, payload);
  }

  async function _request(path, { method = "POST", body = null, query = null } = {}) {
    let url = path;
    if (query) {
      const params = new URLSearchParams();
      Object.keys(query).forEach(k => {
        if (query[k] != null) params.set(k, query[k]);
      });
      const qs = params.toString();
      if (qs) url += "?" + qs;
    }

    const options = { method, headers: {} };
    if (body) {
      options.headers["Content-Type"] = "application/json";
      options.body = JSON.stringify(body);
    }

    let data;
    try {
      const res = await fetch(url, options);
      data = await res.json();
    } catch (e) {
      return { ok: false, error: e.message };
    }
    return data || { ok: false, error: "empty response" };
  }

  function status(providerId) {
    return _request("/api/config/oauth", { method: "GET", query: { provider_id: providerId } });
  }

  function start(providerId) {
    return _request("/api/config/oauth/start", { body: { provider_id: providerId } });
  }

  async function poll(flowId) {
    const data = await _request("/api/config/oauth/poll", { body: { flow_id: flowId } });
    if (data && data.ok && data.status === "success") {
      _emit("model_oauth_login", { provider_id: data.provider_id });
    }
    return data;
  }

  function probe(providerId) {
    return _request("/api/config/oauth/probe", { body: { provider_id: providerId } });
  }

  async function logout(providerId) {
    const data = await _request("/api/config/oauth", { method: "DELETE", body: { provider_id: providerId } });
    if (data && data.ok) _emit("model_oauth_logout", { provider_id: providerId });
    return data;
  }

  return { status, start, poll, probe, logout };
})();
