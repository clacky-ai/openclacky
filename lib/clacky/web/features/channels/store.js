// ── Channels · store — channel status data + Agent-driven actions ──────────
//
// Channels is an Agent-First panel: no config forms. The store fetches platform
// status and runs "open a session and send a /channel-manager command" actions.
// It never renders — it emits events the view reacts to.
//
// Internal bus always live; Clacky.ext.emit mirrors to the extension bus.
//
// `Channels` stays the single public facade.
//
// Depends on: Sessions, I18n, Clacky.ext.
// ───────────────────────────────────────────────────────────────────────────

const ChannelsStore = (() => {
  let _channels = [];
  let _statusMessages = true;
  let _processMessages = false;
  let _progressCards = true;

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

  const state = {
    get channels() { return _channels; },
    get statusMessages() { return _statusMessages; },
    get processMessages() { return _processMessages; },
    get progressCards() { return _progressCards; },
  };

  // Create a session, register it, queue a command, and navigate to it.
  async function _sendToAgent(command, sessionName) {
    try {
      await Sessions.startWith(command, { name: sessionName });
    } catch (e) {
      alert("Error: " + e.message);
    }
  }

  const Channels = {
    on: _on,
    state,

    /** Fetch channel status; emit so the view re-renders. */
    async load({ silent = false } = {}) {
      if (!silent) _emit("channels:loading");
      try {
        const res  = await fetch("/api/channels");
        const data = await res.json();
        _channels      = data.channels || [];
        _statusMessages = data.status_messages === true;
        _processMessages = data.process_messages === true;
        _progressCards = data.progress_cards !== false;
        _emit("channels:changed", { channels: _channels, status_messages: _statusMessages, process_messages: _processMessages, progress_cards: _progressCards });
      } catch (e) {
        _emit("channels:error", { message: e.message });
      }
    },

    /** Toggle a channel instance's enabled flag; reload silently on success. */
    async toggle(platform, desired, instanceId) {
      const body = { enabled: desired };
      if (instanceId) body.instance_id = instanceId;
      const res = await fetch(`/api/channels/${encodeURIComponent(platform)}/enabled`, {
        method:  "PATCH",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify(body),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "toggle failed");
      await Channels.load({ silent: true });
    },

    /** Delete a channel instance; reload silently on success. */
    async remove(platform, instanceId) {
      const id = instanceId || "default";
      const res = await fetch(`/api/channels/${encodeURIComponent(platform)}/instances/${encodeURIComponent(id)}`, {
        method: "DELETE",
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "delete failed");
      await Channels.load({ silent: true });
    },

    /** Rename a channel instance; reload silently on success. */
    async rename(platform, instanceId, name) {
      const id = instanceId || "default";
      const res = await fetch(`/api/channels/${encodeURIComponent(platform)}/instances/${encodeURIComponent(id)}`, {
        method:  "PATCH",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ name }),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "rename failed");
      await Channels.load({ silent: true });
    },

    /** Toggle the global status messages flag; reload silently on success. */
    async setStatusMessages(desired) {
      const res = await fetch("/api/channels/status_messages", {
        method:  "PATCH",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ status_messages: desired }),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "update failed");
      await Channels.load({ silent: true });
    },

    /** Toggle the global process messages flag; reload silently on success. */
    async setProcessMessages(desired) {
      const res = await fetch("/api/channels/process_messages", {
        method:  "PATCH",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ process_messages: desired }),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "update failed");
      await Channels.load({ silent: true });
    },

    /** Toggle the global progress cards flag; reload silently on success. */
    async setProgressCards(desired) {
      const res = await fetch("/api/channels/progress_cards", {
        method:  "PATCH",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ progress_cards: desired }),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "update failed");
      await Channels.load({ silent: true });
    },

    /** Start a QR bind task for a platform; returns { taskId, connectUrl, expiresIn }. */
    async qrStart(platform, instanceId) {
      const body = instanceId ? { instance_id: instanceId } : {};
      const res = await fetch(`/api/channels/${platform}/qr/start`, {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify(body),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "failed to start QR binding");
      return {
        taskId:     data.task_id,
        connectUrl: data.connect_url || data.auth_url,
        expiresIn:  data.expires_in || 0,
      };
    },

    /** Poll a QR bind task; returns status pending|completed|expired. */
    async qrPoll(platform, taskId) {
      const res = await fetch(`/api/channels/${platform}/qr/poll`, {
        method:  "POST",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify({ task_id: taskId }),
      });
      const data = await res.json();
      const err  = new Error(data.error || "failed to poll QR binding");
      err.status = res.status;
      if (!res.ok || !data.ok) throw err;
      return data.status;
    },

    /** Replace the blocked_users list of a channel instance. */
    async setBlockedUsers(platform, instanceId, userIds) {
      const body = { blocked_users: Array.isArray(userIds) ? userIds : [] };
      if (instanceId) body.instance_id = instanceId;
      const res = await fetch(`/api/channels/${encodeURIComponent(platform)}/blocked_users`, {
        method:  "PUT",
        headers: { "Content-Type": "application/json" },
        body:    JSON.stringify(body),
      });
      const data = await res.json();
      if (!res.ok || !data.ok) throw new Error(data.error || "update failed");
      await Channels.load({ silent: true });
    },

    /** Feishu group chats the bot is in. Returns the raw API payload. */
    async feishuChats(instanceId) {
      const q = instanceId ? `?instance_id=${encodeURIComponent(instanceId)}` : "";
      const res = await fetch(`/api/channels/feishu/chats${q}`);
      return res.json();
    },

    /** Members of one Feishu group chat. Returns the raw API payload. */
    async feishuChatMembers(chatId, instanceId) {
      const q = instanceId ? `?instance_id=${encodeURIComponent(instanceId)}` : "";
      const res = await fetch(`/api/channels/feishu/chats/${encodeURIComponent(chatId)}/members${q}`);
      return res.json();
    },

    /** Feishu users this machine has talked to, read from session files. */
    async feishuRecentUsers(instanceId) {
      const q = instanceId ? `?instance_id=${encodeURIComponent(instanceId)}` : "";
      const res = await fetch(`/api/channels/feishu/recent_users${q}`);
      return res.json();
    },

    /** Open a session and run the channel doctor / setup commands. */
    runTest(command, name)  { return _sendToAgent(command, name); },
    openSetup(command, name) { return _sendToAgent(command, name); },
    sendToAgent: _sendToAgent,
  };

  return Channels;
})();

const Channels = ChannelsStore;
