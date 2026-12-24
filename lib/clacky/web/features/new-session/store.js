// ── NewSession · store — agent list + selection + advanced options ────────
//
// Owns the state for the "new session" landing page: the list of agents
// fetched from /api/agents, the current selection (reopens on the agent picked
// here last time, or General on a first visit — the Settings > General default
// agent does not apply to this page),
// and the advanced-options form values (name / model / working dir / init).
// It never renders — NewSessionView owns the DOM.
//
// Also handles session creation: POST /api/sessions with the current selection
// and returns the created session summary. Sending the first message is the
// caller's job (via Sessions.setPendingMessage + Sessions.select).
//
// Depends on: Clacky.ext (for cross-module event emit).
// ───────────────────────────────────────────────────────────────────────────

const NewSessionStore = (() => {
  // The picker has its own memory, independent of Settings > General: that
  // setting drives channel sessions and Session 1, while this page remembers
  // whatever the user clicked here last.
  const LS_AGENT_KEY   = "clacky-new-session-last-agent";
  const LS_PROJECT_KEY = "clacky-new-session-last-project";

  const _state = {
    agents: [],
    selectedAgentId: null,
    defaultDir: "",
    models: [],
    advanced: {
      name: "",
      modelId: "",
      workingDir: "",
      initProject: false,
      projectId: null,
      // Reasoning stop for the session about to be created. Empty = leave the
      // agent default ("off") alone.
      reasoningEffort: "",
      // Variant pinned under the chosen card (name from the provider's
      // lineup). Empty = the card's own model. Applied server-side once the
      // create request has minted the session — a pin is per-session state.
      subModel: "",
    },
    advancedOpen: false,
    creating: false,
    // Branch state of the selected project's working dir. `loaded` separates
    // "never fetched" from "fetched, not a repo" so the chip can hide quietly.
    git: { key: null, projectId: null, dir: "", loaded: false, loading: false, repo: false, branch: "", branches: [] },
  };

  const _listeners = {};

  function _on(event, handler) {
    (_listeners[event] ||= []).push(handler);
    return () => {
      const list = _listeners[event];
      const i = list ? list.indexOf(handler) : -1;
      if (i >= 0) list.splice(i, 1);
    };
  }

  function _emit(event, payload) {
    (_listeners[event] || []).forEach((h) => h(payload));
    if (window.Clacky && Clacky.ext) Clacky.ext.emit(event, payload);
  }

  async function loadAgents() {
    try {
      const res = await fetch("/api/agents");
      if (!res.ok) return;
      const data = await res.json();
      // Hidden agents are still returned (so existing sessions can resolve
      // their display names) but must not appear in the new-session picker.
      _state.agents = ((data && data.agents) || []).filter((a) => !a.hidden);

      // Reopen on the agent picked here last time; General on a first visit.
      // The saved id can go stale (agent removed or hidden), so fall through
      // to General and then to whatever is first in the list.
      const saved = localStorage.getItem(LS_AGENT_KEY);
      const known = (id) => !!id && _state.agents.some((a) => a.id === id);
      const preferred = [saved, "general"].find(known);
      _state.selectedAgentId = preferred
        || (_state.agents[0] && _state.agents[0].id)
        || "general";

      _emit("newSession:agents-loaded", { agents: _state.agents });
      _emit("newSession:selection-changed", { agentId: _state.selectedAgentId });

      // Restore last-used project from localStorage.
      const lastProject = localStorage.getItem(LS_PROJECT_KEY);
      if (lastProject) _state.advanced.projectId = lastProject;
    } catch (e) {
      console.error("Failed to load agents:", e);
    }
  }

  // Remembered for the next visit — unless `persist: false`, used by deep links
  // so that arriving from a shared link does not overwrite the user's own pick.
  function selectAgent(agentId, opts = {}) {
    if (!agentId || agentId === _state.selectedAgentId) return;
    const found = _state.agents.find((a) => a.id === agentId);
    if (!found) return;
    _state.selectedAgentId = agentId;
    if (opts.persist !== false) localStorage.setItem(LS_AGENT_KEY, agentId);
    _emit("newSession:selection-changed", { agentId });
  }

  function currentAgent() {
    return _state.agents.find((a) => a.id === _state.selectedAgentId) || null;
  }

  function toggleAdvanced(open) {
    _state.advancedOpen = open === undefined ? !_state.advancedOpen : !!open;
    _emit("newSession:advanced-toggled", { open: _state.advancedOpen });
  }

  function updateAdvanced(patch) {
    Object.assign(_state.advanced, patch);
    // Persist last-selected project so it's restored on next visit.
    if ("projectId" in patch) {
      if (patch.projectId) {
        localStorage.setItem(LS_PROJECT_KEY, patch.projectId);
      } else {
        localStorage.removeItem(LS_PROJECT_KEY);
      }
    }
    _emit("newSession:advanced-changed", { advanced: _state.advanced });
  }

  async function loadModels() {
    try {
      const res = await fetch("/api/config");
      if (!res.ok) return [];
      const data = await res.json();
      const models = (data && data.models) || [];
      _state.models = models;
      return models;
    } catch (e) {
      console.error("Failed to load models:", e);
      return [];
    }
  }

  async function loadDefaultDirectory() {
    try {
      const res = await fetch("/api/dirs");
      if (!res.ok) return "";
      const data = await res.json();
      let dir = (data && data.default) || "";
      if (!dir && data && data.home) {
        dir = data.home.replace(/\/+$/, "") + "/clacky_workspace";
      }
      if (!dir) return "";
      _state.defaultDir = dir;
      return dir;
    } catch (e) {
      return "";
    }
  }

  // ── Git state of the selected project's working dir ──────────────────────
  // Only the branch chip cares, so failures collapse to `repo: false` rather
  // than surfacing an error the user cannot act on. Keyed by project + dir
  // because a session's working dir may point at a different repo entirely.
  function gitKey(projectId, dir) {
    return `${projectId || ""}\u0000${dir || ""}`;
  }

  async function loadGitInfo(projectId, { dir = "", force = false } = {}) {
    const key = gitKey(projectId, dir);
    if (!projectId) {
      if (_state.git.key || !_state.git.loaded) {
        _state.git = { key: null, projectId: null, dir: "", loaded: true, loading: false, repo: false, branch: "", branches: [] };
        _emit("newSession:git-changed", { git: _state.git });
      }
      return _state.git;
    }
    if (!force && _state.git.loaded && _state.git.key === key) return _state.git;
    if (!force && _state.git.loading && _state.git.key === key) return _state.git;

    _state.git = {
      key,
      projectId: String(projectId),
      dir:       dir || "",
      loaded:    false,
      loading:   true,
      repo:      false,
      branch:    "",
      branches:  [],
    };
    _emit("newSession:git-changed", { git: _state.git });

    let data = null;
    try {
      data = await Projects.gitInfo(projectId, dir);
    } catch (e) {
      data = { repo: false };
    }
    // A slow response for a project the user already switched away from must
    // not overwrite the newer one.
    if (_state.git.key !== key) return _state.git;

    _state.git = {
      key,
      projectId: String(projectId),
      dir:       dir || "",
      loaded:    true,
      loading:   false,
      repo:      !!(data && data.repo),
      branch:    (data && data.branch) || "",
      branches:  (data && data.branches) || [],
    };
    _emit("newSession:git-changed", { git: _state.git });
    return _state.git;
  }

  /** Merge a checkout response into the cached git state. */
  function applyGitState(data) {
    if (!data) return _state.git;
    _state.git = {
      ..._state.git,
      loaded:   true,
      loading:  false,
      repo:     true,
      branch:   data.branch || _state.git.branch,
      branches: data.branches || _state.git.branches,
    };
    _emit("newSession:git-changed", { git: _state.git });
    return _state.git;
  }

  function _autoName(existingSessions) {
    const maxN = (existingSessions || []).reduce((max, s) => {
      const m = s.name && s.name.match(/^Session (\d+)$/);
      return m ? Math.max(max, parseInt(m[1], 10)) : max;
    }, 0);
    return "Session " + (maxN + 1);
  }

  async function createSession({ existingSessions, useDefaults = false } = {}) {
    if (_state.creating) return null;
    _state.creating = true;
    _emit("newSession:creating", { creating: true });

    try {
      // useDefaults=true: quick-create from sidebar — ignore the /#new draft
      // (agent / name / model / dir / project) so the session always starts clean.
      // Quick-create omits agent_profile so the server applies the default
      // agent, which is correct even before /api/agents has been loaded.
      const agentId = useDefaults ? null : _state.selectedAgentId;
      const adv = _state.advanced;
      const name = (!useDefaults && adv.name.trim()) || _autoName(existingSessions);

      const payload = { name, source: "manual" };
      if (agentId) payload.agent_profile = agentId;
      if (!useDefaults) {
        if (adv.workingDir.trim()) payload.working_dir = adv.workingDir.trim();
        if (adv.modelId) payload.model_id = adv.modelId;
        if (adv.projectId) payload.project_id = adv.projectId;
        if (adv.reasoningEffort) payload.reasoning_effort = adv.reasoningEffort;
        if (adv.subModel) payload.sub_model = adv.subModel;
      }

      const res = await fetch("/api/sessions", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(payload),
      });
      const data = await res.json();

      if (!res.ok) {
        const msg = data.error || "unknown error";
        const friendly = res.status === 409
          ? I18n.t("sessions.dirNotEmpty")
          : I18n.t("sessions.createError") + msg;
        alert(friendly);
        return null;
      }

      return data.session || null;
    } catch (e) {
      alert(I18n.t("sessions.createError") + e.message);
      return null;
    } finally {
      _state.creating = false;
      _emit("newSession:creating", { creating: false });
    }
  }

  function reset() {
    _state.advanced.name = "";
    _state.advanced.initProject = false;
    // projectId is intentionally kept — restored on next visit from localStorage.
    _emit("newSession:reset", {});
  }

  async function fetchSkillsForAgent(agentId) {
    try {
      const res = await fetch(`/api/agents/${encodeURIComponent(agentId)}/skills`);
      if (!res.ok) return [];
      const data = await res.json();
      return data.skills || [];
    } catch (e) {
      console.error("Failed to load skills:", e);
      return [];
    }
  }

  async function loadUserName() {
    try {
      const res = await fetch("/api/profile");
      if (!res.ok) return "";
      const data = await res.json();
      return (data.user && data.user.name) || "";
    } catch (e) {
      return "";
    }
  }

  return {
    get state() { return _state; },
    on: _on,
    loadAgents,
    selectAgent,
    currentAgent,
    toggleAdvanced,
    updateAdvanced,
    loadModels,
    loadDefaultDirectory,
    loadGitInfo,
    gitKey,
    applyGitState,
    createSession,
    fetchSkillsForAgent,
    loadUserName,
    reset,
  };
})();

window.NewSessionStore = NewSessionStore;
