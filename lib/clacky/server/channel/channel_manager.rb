# frozen_string_literal: true

require_relative "channel_ui_controller"

module Clacky
  module Channel
    # ChannelManager starts and supervises IM platform adapter threads.
    # When an inbound message arrives it:
    #   1. Resolves (or auto-creates) a Session bound to this IM identity
    #   2. Retrieves the WebUIController for that session
    #   3. Creates a ChannelUIController and subscribes it to the WebUIController
    #   4. Runs the agent task via run_agent_task (same as HttpServer)
    #   5. Unsubscribes the ChannelUIController when the task finishes
    #
    # Thread model: each adapter runs two long-lived threads (read loop + ping).
    # ChannelManager itself is non-blocking — call #start from HttpServer after
    # the WEBrick server has started.
    #
    # Session binding: the first message from an IM identity automatically creates
    # a new session and binds it. Users can use /bind <session_id> to switch to an
    # existing WebUI session instead. Bindings are stored in the session registry as
    # :channel_keys => Set of channel key strings.
    # WebUI sessions are persisted by HttpServer — channel adds no extra persistence.
    class ChannelManager
      # @param session_registry   [Clacky::Server::SessionRegistry]
      # @param session_builder    [Proc] (name:, working_dir:) => session_id — from HttpServer
      # @param run_agent_task     [Proc] (session_id, agent, &task) — from HttpServer
      # @param interrupt_session  [Proc] (session_id) — from HttpServer
      # @param persist_session    [Proc] (agent) — from HttpServer; flushes the agent to
      #   its session file. Needed because clearing a stale channel_info must survive a
      #   restart, and ChannelManager has no direct access to the session store.
      # @param channel_config     [Clacky::ChannelConfig]
      # @param binding_mode       [:chat | :chat_user | :user] how to map IM identities to sessions.
      #   :chat (default)      — one session per chat (all users in a chat share it).
      #   :chat_user           — one session per (chat, user) pair.
      #   :user                — one session per user (merges all chats).
      def initialize(session_registry:, session_builder:, run_agent_task:, interrupt_session:, channel_config:, persist_session: nil, binding_mode: :chat, work_service: nil)
        @work_service      = work_service
        @registry          = session_registry
        @session_builder   = session_builder
        @run_agent_task    = run_agent_task
        @interrupt_session = interrupt_session
        @persist_session   = persist_session
        @channel_config    = channel_config
        @binding_mode      = binding_mode
        @adapters          = []
        @adapter_threads   = []
        @running           = false
        @mutex             = Mutex.new
        @session_counters  = {}
        @binding_mutex     = Mutex.new
        @dedup_mutex       = Mutex.new
        @last_message      = {}  # channel_key => [digest, monotonic_time]
      end

      # Start all enabled adapter instances in background threads. Non-blocking.
      def start
        enabled = @channel_config.enabled_instances
        if enabled.empty?
          Clacky::Logger.info("[ChannelManager] No channels configured — skipping")
          return
        end

        labels = enabled.map { |platform, inst| instance_label(platform, inst["id"]) }
        Clacky::Logger.info("[ChannelManager] Starting channels: #{labels.join(", ")}")
        @running = true

        restore_channel_bindings

        enabled.each { |platform, inst| start_adapter(platform, inst["id"]) }
      end

      # Stop all adapters gracefully.
      def stop
        @running = false
        @mutex.synchronize do
          @adapters.each { |adapter| safe_stop_adapter(adapter) }
          @adapters.clear
        end
        # Join adapter threads under one shared budget instead of 1s each: a
        # long-polling adapter (weixin/telegram) can be mid-request and take
        # seconds to notice @running flipped — serial joins would pile up.
        deadline = Time.now + 0.5
        @adapter_threads.each { |t| t.join([deadline - Time.now, 0.01].max) }
        @adapter_threads.clear
      end

      # @return [Array<Symbol>] platforms currently running
      def running_platforms
        @mutex.synchronize { @adapters.map(&:platform_id).uniq }
      end

      # @return [Array<Hash>] running instances as { platform:, instance_id: }
      def running_instances
        @mutex.synchronize do
          @adapters.map { |a| { platform: a.platform_id, instance_id: a.instance_id } }
        end
      end

      # Return the currently-live adapter for a platform (and optionally one
      # configured instance). Thread-safe — acquires @mutex to read @adapters.
      #
      # A nil instance id resolves to the default instance, falling back to the
      # first running adapter of that platform. An explicit id never falls back
      # to another instance, so replies can't leak between two Feishu apps.
      # @param platform [Symbol, String]
      # @param instance_id [String, nil]
      # @return [Object, nil]
      def adapter_for(platform, instance_id = nil)
        platform = platform.to_sym
        @mutex.synchronize do
          if instance_id.nil? || instance_id.to_s.empty?
            @adapters.find { |a| a.platform_id == platform && a.instance_id == ChannelConfig::DEFAULT_INSTANCE_ID } ||
              @adapters.find { |a| a.platform_id == platform }
          else
            @adapters.find { |a| a.platform_id == platform && a.instance_id == instance_id.to_s }
          end
        end
      end

      # Proactively send a message to a user on the given platform.
      #
      # For Weixin (iLink protocol) a context_token is required for every outbound
      # message.  This method looks up the most-recently cached token for user_id.
      # If no token is found the message cannot be delivered and nil is returned.
      #
      # For Feishu and WeCom the chat_id / user_id is sufficient — no token needed.
      #
      # @param platform [Symbol, String] e.g. :weixin, :feishu, :wecom
      # @param user_id  [String]         IM user identifier
      # @param message  [String]         plain-text (or markdown) message to send
      # @param instance_id [String, nil] nil uses the default instance
      # @return [Hash, nil]  adapter result hash, or nil on failure
      def send_to_user(platform, user_id, message, instance_id = nil)
        platform = platform.to_sym
        adapter  = adapter_for(platform, instance_id)

        unless adapter
          Clacky::Logger.warn("[ChannelManager] send_to_user: no running adapter for #{instance_label(platform, instance_id)}")
          return nil
        end

        Clacky::Logger.info("[ChannelManager] send_to_user #{instance_label(platform, instance_id)} → #{user_id}")
        adapter.send_text(user_id, message)
      rescue StandardError => e
        Clacky::Logger.error("[ChannelManager] send_to_user failed: #{e.message}")
        nil
      end

      # Return a list of known user IDs for the given platform (or instance).
      # Collected from every message that has been processed since the server started.
      # Weixin stores context_tokens keyed by user_id; feishu/wecom track chat_ids
      # via the session binding table in the registry.
      #
      # @param platform [Symbol, String]
      # @param instance_id [String, nil] nil aggregates every instance
      # @return [Array<String>]
      def known_users(platform, instance_id = nil)
        platform = platform.to_sym
        adapter  = adapter_for(platform, instance_id)
        return [] unless adapter

        # Weixin adapter exposes @context_tokens whose keys are user_ids
        if adapter.respond_to?(:context_token_user_ids)
          return adapter.context_token_user_ids
        end

        # Fallback: scan session registry for channel_keys matching this platform.
        # Key formats depend on binding_mode:
        #   :user       → "platform:user:USER_ID"
        #   :chat       → "platform:chat:CHAT_ID"
        #   :chat_user  → "platform:chat:CHAT_ID:user:USER_ID"
        # Extra instances prefix the platform with "platform#instance_id".
        #
        # For send_text we need the chat_id (Feishu/WeCom use chat_id as the
        # receive_id for outbound messages), so we extract the chat portion.
        ids = []
        @registry.list(archived: nil).each do |summary|
          @registry.with_session(summary[:id]) do |s|
            (s[:channel_keys] || []).each do |key|
              remainder = channel_key_payload(key, platform, instance_id)
              next unless remainder

              ids << extract_chat_id(remainder)
            end
          end
        end
        ids.compact.uniq
      end

      # Hot-reload platform adapters with updated config.
      # With an instance id, only that instance is restarted; without one, every
      # enabled instance of the platform is rebuilt.
      # @param platform [Symbol]
      # @param config [Clacky::ChannelConfig]
      # @param instance_id [String, nil]
      def reload_platform(platform, config, instance_id = nil)
        @channel_config = config

        @mutex.synchronize do
          targets = @adapters.select do |a|
            a.platform_id == platform &&
              (instance_id.nil? || instance_id.to_s.empty? || a.instance_id == instance_id.to_s)
          end
          targets.each { |a| safe_stop_adapter(a) }
          @adapters.reject! { |a| targets.include?(a) }
        end

        if instance_id.nil? || instance_id.to_s.empty?
          config.instances(platform).each do |inst|
            start_adapter(platform, inst["id"]) if inst["enabled"]
          end
        elsif config.enabled?(platform, instance_id)
          start_adapter(platform, instance_id)
        end

        if @adapters.any? { |a| a.platform_id == platform }
          Clacky::Logger.info("[ChannelManager] #{instance_label(platform, instance_id)} adapter reloaded")
        else
          Clacky::Logger.info("[ChannelManager] #{instance_label(platform, instance_id)} disabled — adapter not started")
        end
      end


      # Replace in-memory channel config without restarting adapters.
      # Applies instantly to settings like status_messages.
      def update_config(config)
        @channel_config = config
      end

      def start_adapter(platform, instance_id = nil)
        klass = Adapters.find(platform)
        unless klass
          Clacky::Logger.warn("[ChannelManager] No adapter registered for :#{platform} — skipping")
          return
        end

        raw_config = @channel_config.platform_config(platform, instance_id)
        return if raw_config.nil?

        inst = @channel_config.instance(platform, instance_id)
        id   = inst ? inst["id"] : ChannelConfig::DEFAULT_INSTANCE_ID

        already_running = @mutex.synchronize do
          @adapters.any? { |a| a.platform_id == platform.to_sym && a.instance_id == id }
        end
        return if already_running

        Clacky::Logger.info("[ChannelManager] Initializing #{instance_label(platform, id)} adapter")
        adapter = klass.new(raw_config)
        adapter.instance_id   = id
        adapter.instance_name = inst["name"].to_s if inst

        errors = adapter.validate_config(raw_config)
        if errors.any?
          Clacky::Logger.warn("[ChannelManager] Config errors for #{instance_label(platform, id)}: #{errors.join(", ")}")
          return
        end

        @mutex.synchronize { @adapters << adapter }
        Clacky::Logger.info("[ChannelManager] #{instance_label(platform, id)} adapter ready, starting thread")

        thread = Clacky::ThreadRegistry.spawn(name: adapter_thread_name(platform, id)) do
          adapter_loop(adapter)
        end

        @adapter_threads << thread
      end

      def adapter_loop(adapter)
        Clacky::Logger.info("[ChannelManager] #{adapter_label(adapter)} adapter loop started")
        adapter.start do |event|
          event[:channel_instance_id] ||= adapter.instance_id
          summary = event[:text].to_s.lines.first.to_s.strip[0, 80]
          summary = "[image]" if summary.empty? && !event[:files].to_a.empty?
          Clacky::Logger.info("[ChannelManager] #{adapter_label(adapter)} message from #{event[:user_id]} in #{event[:chat_id]}: #{summary}")
          route_message(adapter, event)
        rescue StandardError => e
          Clacky::Logger.warn("[ChannelManager] Error routing #{adapter_label(adapter)} message: #{e.message}\n#{e.backtrace.first(3).join("\n")}")
          adapter.send_text(event[:chat_id], "Error: #{e.message}")
        end
      rescue StandardError => e
        if @running && !Clacky::Shutdown.requested?
          Clacky::Logger.warn("[ChannelManager] #{adapter_label(adapter)} adapter crashed: #{e.message}\n#{e.backtrace.first(3).join("\n")}")
          Clacky::Logger.info("[ChannelManager] #{adapter_label(adapter)} restarting in 5s...")
          Clacky::Shutdown.sleep(5)
          retry
        else
          # Shutting down — the adapter was stopped, not crashed (e.g. a ws
          # socket closed mid-read raises EBADF). Keep the log quiet.
          Clacky::Logger.debug("[ChannelManager] #{adapter_label(adapter)} adapter stopped: #{e.message}")
        end
      end

      def route_message(adapter, event)
        event[:channel_instance_id] ||= adapter.instance_id

        if event[:observe_only]
          return
        end

        if event[:unsupported]
          adapter.send_text(event[:chat_id], "Sorry, this message type is not supported.")
          return
        end

        text  = event[:text]&.strip
        files = event[:files] || []
        return if (text.nil? || text.empty?) && files.empty?

        # Safety net against adapter-side message storms: drop an identical message
        # repeated on the same channel within a short window. A real user never
        # sends the exact same text+files twice within DEDUP_WINDOW seconds, but a
        # misbehaving adapter (or noisy IM system messages) can, which would
        # otherwise spin the interrupt→restart loop below indefinitely.
        if duplicate_message?(event, text, files)
          Clacky::Logger.info("[ChannelManager] Dropping duplicate message on #{channel_key(event)} within #{DEDUP_WINDOW}s")
          return
        end

        # A setup request from a conversation claims one chat, once. Consume
        # the target after persisting the binding; other chats keep normal routing.
        @binding_mutex.synchronize do
          instance = @channel_config.instance(event[:platform], event[:channel_instance_id])
          target_id = instance && instance["bind_session_id"]
          unless target_id.to_s.empty?
            unless @registry.ensure(target_id)
              adapter.send_text(event[:chat_id], "The conversation selected during setup no longer exists. Configure the channel again.")
              return
            end
            bind_session(event, target_id)
            instance.delete("bind_session_id")
            @channel_config.save
          end
        end

        # Handle built-in commands
        if text&.match?(KNOWN_COMMAND)
          handle_command(adapter, event, text)
          return
        end

        return if @work_service&.receive_event(adapter.platform_id, event)

        session_id = resolve_session(event)
        if session_id
          bind_key_to_session(channel_key(event), session_id)
        else
          session_id = auto_create_session(adapter, event)
        end

        session = @registry.get(session_id)
        unless session
          Clacky::Logger.warn("[ChannelManager] Session #{session_id[0, 8]} not found in registry after create")
          adapter.send_text(event[:chat_id], "Failed to initialize session. Please try again.")
          return
        end

        sub_count = web_ui_for_session_diag(session_id)
        Clacky::Logger.info("[ChannelManager] Routing to session #{session_id[0, 8]} (status=#{session[:status]}, text=#{text.inspect}, channel_subs=#{sub_count})")

        # Group chats queue additional messages instead of interrupting the
        # running task: each sender gets a "queued" card and the task worker
        # drains channel-queued entries in FIFO order once the current task
        # settles (success, error or /stop). Direct chats steer the running
        # task below; plain interrupt is only left for group fallbacks.
        race_context = nil
        if event[:chat_type] == :group
          queued = queue_group_message(adapter, event, session_id, session, text, files)
          return if queued == true
          # The task settled between the status check and the enqueue: the
          # prepared card is handed back so the run about to start reuses it
          # instead of closing it as interrupted and sending another one.
          race_context = queued if queued.is_a?(Hash)
          # The snapshot above predates the enqueue attempt; refresh it so the
          # running check below sees the current status.
          session = @registry.get(session_id) || session if race_context
        end

        # IM clients split one "text + image" send into two separate events a
        # few hundred ms apart (text first, image second). Interrupting the
        # text task when the image arrives drops the text and sends a second
        # "thinking" placeholder, so a direct chat message that lands while a
        # task is running is steered into that task instead.
        if event[:chat_type] != :group && session[:status] == :running &&
           append_to_running_task(session_id, event, text, files)
          return
        end

        # If session is running, interrupt it AND wait for the old thread to
        # actually unwind before starting a new task. Without the join, two
        # threads briefly race on the same agent/history and the old thread
        # can land an assistant.tool_calls message that the new thread then
        # ships to the LLM with no matching tool result — DeepSeek (strict
        # OpenAI-compat) rejects this with HTTP 400 "insufficient tool
        # messages following tool_calls message". CLI already waits via
        # join(2); if shutdown is slow, retain the input instead of overlapping work.
        if session[:status] == :running
          Clacky::Logger.info("[ChannelManager] Session busy, interrupting previous task")
          if race_context
            channel_ui_for_session(session_id)&.discard_queued_card(race_context[:progress_id])
            race_context = nil
          end
          old_thread = nil
          @registry.with_session(session_id) { |s| old_thread = s[:thread] }
          @interrupt_session.call(session_id)
          channel_ui_for_session(session_id)&.interrupt_task
          if old_thread&.alive?
            old_thread.join(2)
            if old_thread.alive?
              msg_created_at = Time.now.to_f
              session[:agent].enqueue_input(build_prompt_with_context(event, text), files: files,
                                             display_text: text, source: :channel, created_at: msg_created_at)
              web_ui = session[:ui]
              unless (text.nil? || text.empty?) && files.empty?
                web_ui&.show_user_message(text, created_at: msg_created_at, source: :channel, files: files)
              end
              adapter.send_text(event[:chat_id], "The current task is still stopping. Your message remains queued.")
              return
            end
          end
        end

        agent  = session[:agent]
        web_ui = session[:ui]

        # Set channel info on the agent so session context includes platform/sender.
        agent.channel_info = extract_channel_info(event) if agent.respond_to?(:channel_info=)

        # Re-attach channel UI if it was dropped (session was evicted from memory and rebuilt by ensure).
        ensure_channel_ui_subscribed(session_id, event)

        # Update reply context so responses thread under the current message.
        channel_ui_for_session(session_id)&.update_message_context(event)

        # Sync the inbound message to WebUI so it shows up in the browser session.
        # source: :channel prevents the message from being echoed back to the IM channel.
        # created_at is shared with agent.run so the live bubble, the history
        # entry, and the frontend dedup set all key off the same timestamp.
        msg_created_at = Time.now.to_f
        unless (text.nil? || text.empty?) && files.empty?
          web_ui&.show_user_message(text, created_at: msg_created_at, source: :channel, files: files)
        end

        # Prepend buffered group history so the agent knows what was discussed
        # before it was @-mentioned. Buffer is cleared atomically on take.
        # WebUI always receives the raw user text — context is agent-only.
        prompt = build_prompt_with_context(event, text)

        # Start typing keepalive BEFORE sending any message.
        # sendmessage cancels the typing indicator in WeChat protocol,
        # so keepalive must be running when "Thinking..." is sent so it
        # immediately re-asserts the typing state after that message.
        chat_id       = event[:chat_id]
        context_token = event[:context_token]
        adapter.start_typing_keepalive(chat_id, context_token) if adapter.respond_to?(:start_typing_keepalive)

        # Acknowledge to the IM channel only — WebUI doesn't need progress noise.
        channel_ui = channel_ui_for_session(session_id)
        if channel_ui && race_context
          # Adopt the card prepared before the race as this task's progress card.
          channel_ui.show_queued_input_started({}, channel_context: race_context)
        elsif channel_ui
          channel_ui.start_task
        elsif @channel_config.status_messages_enabled?
          adapter.send_text(chat_id, Clacky::I18n.t("channel.progress.thinking"))
        end

        @run_agent_task.call(session_id, agent) do
          begin
            Clacky::Logger.info("[ChannelManager] agent.run START session=#{session_id[0, 8]} text=#{text.inspect}")
            agent.run(prompt, files: files, display_text: text, created_at: msg_created_at)
            Clacky::Logger.info("[ChannelManager] agent.run END   session=#{session_id[0, 8]} text=#{text.inspect}")
          rescue StandardError => e
            Clacky::Logger.error("[ChannelManager] agent.run RAISED session=#{session_id[0, 8]} #{e.class}: #{e.message}\n#{e.backtrace.first(8).join("\n")}")
            raise
          ensure
            adapter.stop_typing_keepalive(chat_id) if adapter.respond_to?(:stop_typing_keepalive)
          end
        end
      end

      def bind_session(event, session_id)
        raise ArgumentError, "Session not found" unless @registry.ensure(session_id)
        key = channel_key(event)
        # Detach channel_ui from the old session's web_ui, reattach to the new one.
        # Stale channel_info for this key is then cleared from every other session
        # (including ones evicted from memory) so resolve_session and
        # restore_channel_bindings never see two sessions claim the same key.
        old_session_id = resolve_session(event)
        channel_ui = old_session_id ? channel_ui_for_session(old_session_id) : nil
        cleared_agent = nil

        if channel_ui
          @registry.with_session(old_session_id) do |s|
            s[:ui]&.unsubscribe_channel(channel_ui)
            s.delete(:channel_ui)
            agent = s[:agent]
            if agent&.channel_info && channel_key_from_info(agent.channel_info) == key
              agent.channel_info = nil
              cleared_agent = agent
            end
          end
        else
          channel_ui = ChannelUIController.new(event, -> { adapter_for(event[:platform], event[:channel_instance_id]) }, -> { @channel_config.status_messages_enabled? }, -> { @channel_config.process_messages_enabled? }, -> { @channel_config.progress_cards_enabled? })
        end

        @persist_session&.call(cleared_agent) if cleared_agent
        clear_channel_info_for_key(key, keep_session_id: session_id)

        bind_key_to_session(key, session_id)
        bound_agent = nil
        @registry.with_session(session_id) do |s|
          s[:ui]&.subscribe_channel(channel_ui)
          s[:channel_ui] = channel_ui

          # Stamp channel_info now instead of waiting for the next inbound message
          # (see route_message): a restart in between would otherwise find no session
          # carrying this key and drop the binding.
          agent = s[:agent]
          if agent
            agent.channel_info = extract_channel_info(event)
            bound_agent = agent
          end
        end

        # Flush outside with_session: the registry mutex must not be held across file IO.
        @persist_session&.call(bound_agent) if bound_agent

        Clacky::Logger.info("[ChannelManager] Bound #{key} -> session #{session_id[0, 8]}")
        session_id
      end

      def handle_command(adapter, event, text)
        chat_id = event[:chat_id]
        key     = channel_key(event)

        case text
        when %r{\A/([?？]|h|help)\z}i
          adapter.send_text(chat_id, COMMAND_HELP)

        when "/new", "/clear"
          session_id = auto_create_session(adapter, event)
          adapter.send_text(chat_id, "New session `#{session_id[0, 8]}` created.") if session_id

        when /\A\/model\b/i
          handle_model_command(adapter, event, text)

        when /\A\/skills\b/i
          handle_skills_command(adapter, event)

        when /\A\/bind\s+(\S+)\z/i
          arg = Regexp.last_match(1)
          # Support numeric index from /list (1-based)
          session_id = if arg =~ /\A\d+\z/
            recent = @registry.list.first(5)
            idx = arg.to_i - 1
            recent[idx]&.fetch(:id, nil)
          else
            arg
          end
          unless session_id && @registry.ensure(session_id)
            adapter.send_text(chat_id, "Session not found. Use /list to see available sessions.")
            return
          end

          bind_session(event, session_id)
          adapter.send_text(chat_id, "Bound to session `#{session_id[0, 8]}`.")

        when "/stop"
          session_id = resolve_session(event)
          unless session_id
            adapter.send_text(chat_id, "No session bound.")
            return
          end
          @interrupt_session.call(session_id)
          updated = channel_ui_for_session(session_id)&.interrupt_task
          adapter.send_text(chat_id, "Task interrupted.") unless updated

        when "/unbind"
          unbound = false
          cleared_agents = []
          @registry.list(archived: nil).each do |summary|
            @registry.with_session(summary[:id]) do |s|
              # Set#delete always returns self — use delete? so an unknown key
              # reports "No binding found." instead of a false "Unbound.".
              next unless s[:channel_keys]&.delete?(key)

              unbound = true

              agent = s[:agent]
              if agent&.channel_info && channel_key_from_info(agent.channel_info) == key
                # Clear in memory here rather than relying on clear_channel_info_for_key:
                # that scan reads the on-disk summary, which misses a channel_info that
                # was stamped on this live agent but not persisted yet.
                agent.channel_info = nil
                cleared_agents << agent
              end

              # Detach channel_ui once the last key is gone, otherwise outbound
              # broadcasts keep reaching the IM chat through web_ui's subscriber
              # list even though inbound messages no longer resolve this session.
              # Keys are a Set: a session may still be reachable via another key.
              if s[:channel_keys].empty?
                s[:ui]&.unsubscribe_channel(s[:channel_ui]) if s[:channel_ui]
                s.delete(:channel_ui)
              end
            end
          end

          if unbound
            cleared_agents.each { |agent| @persist_session&.call(agent) }
            # Drop channel_info everywhere else too: restore_channel_bindings would
            # otherwise hand the key to an older session that still carries a stale
            # copy on disk, silently re-binding it after a restart.
            clear_channel_info_for_key(key)
          end

          adapter.send_text(chat_id, unbound ? "Unbound." : "No binding found.")

        when "/status"
          session_id = resolve_session(event)
          if session_id
            session = @registry.get(session_id)
            model = session&.dig(:agent)&.current_model_info
            model_name = model&.dig(:model) || "unknown"
            adapter.send_text(chat_id, "Bound to session `#{session_id[0, 8]}` (status: #{session&.dig(:status) || "unknown"}, model: #{model_name})")
          else
            adapter.send_text(chat_id, "No session bound yet. Send any message to auto-create one.")
          end

        when "/list"
          list_sessions(adapter, chat_id)

        else
          adapter.send_text(chat_id, "Unknown command. Type /? for help.")
        end
      end

      # "/?" is anchored with \z instead of \b because \b never matches after
      # "?" (not a word character), which would let "/?extra" through.
      # "？" is accepted too since Chinese IMEs produce the full-width form.
      KNOWN_COMMAND = %r{\A/(?:[?？]\z|(?:h|help|new|clear|model|skills|bind|stop|unbind|status|list)\b)}i

      COMMAND_HELP = <<~HELP.strip
        Commands:
          /? / /h / /help - show this help
          /new / /clear - start a new session
          /model - show current model, cards & quick-switch list
          /model <n> - switch card by number
          /model s<n> - quick-switch model under current card
          /model off - reset to card default
          /skills - list available skills
          /<skill> <args> - invoke a skill directly
          /bind <n|session_id> - switch to a session (use /list to see numbers)
          /unbind - remove binding
          /stop - interrupt current task
          /status - show current binding
          /list - show recent sessions
      HELP

      def handle_model_command(adapter, event, text)
        chat_id   = event[:chat_id]
        session_id = resolve_session(event)

        unless session_id
          adapter.send_text(chat_id, "No session bound. Send any message to auto-create one first.")
          return
        end

        session = @registry.get(session_id)
        agent = session&.dig(:agent)
        unless agent
          adapter.send_text(chat_id, "Session not ready.")
          return
        end

        arg = text.sub(/\A\/model\s*/i, "").strip

        if arg.empty?
          show_model_list(adapter, chat_id, agent)
        elsif arg =~ /\A\d+\z/
          switch_model_by_index(adapter, chat_id, agent, arg.to_i - 1)
        elsif arg =~ /\As(\d+)\z/i
          switch_quick_by_index(adapter, chat_id, agent, $1.to_i - 1)
        else
          switch_model_by_name(adapter, chat_id, agent, arg)
        end
      end

      def show_model_list(adapter, chat_id, agent)
        info = agent.current_model_info
        current = info&.dig(:model) || "unknown"
        sub     = info&.dig(:sub_model)
        card    = info&.dig(:card_model)

        header  = "Current: #{current}"
        header += " (#{card})" if card && sub && sub != current
        header += " (#{card})" if card && !sub

        result = header

        # Card list
        models = agent.available_models
        unless models.empty?
          lines = models.each_with_index.map do |name, i|
            marker = name == current ? " *" : ""
            "#{i + 1}. #{name}#{marker}"
          end
          result += "\n\nCards (/model <n>):\n#{lines.join("\n")}"
        end

        # Quick-switch models under current provider
        info = agent.current_model_info
        provider_id = Clacky::Providers.find_by_base_url(info&.dig(:base_url))
        if provider_id
          quick = Clacky::Providers.models(provider_id)
          unless quick.empty?
            current_for_quick = sub || current
            quick_lines = quick.each_with_index.map do |name, i|
              marker = name == current_for_quick ? " *" : ""
              "  s#{i + 1}. #{name}#{marker}"
            end
            result += "\n\nQuick switch (/model s<n>):\n#{quick_lines.join("\n")}"
            unless quick.include?(current_for_quick)
              result += "\n(#{current_for_quick} not in this provider; switch card first)"
            end
          end
        end

        adapter.send_text(chat_id, result)
      end

      def switch_model_by_index(adapter, chat_id, agent, idx)
        models = agent.config.chat_models
        if idx < 0 || idx >= models.length
          adapter.send_text(chat_id, "Invalid number. Use /model to see available cards.")
          return
        end

        model_id = models[idx]["id"]
        if agent.switch_model_by_id(model_id)
          new_info = agent.current_model_info
          adapter.send_text(chat_id, "Switched to #{new_info&.dig(:model) || model_id}.")
        else
          adapter.send_text(chat_id, "Failed to switch model.")
        end
      end

      def switch_quick_by_index(adapter, chat_id, agent, idx)
        info = agent.current_model_info
        provider_id = Clacky::Providers.find_by_base_url(info&.dig(:base_url))

        unless provider_id
          adapter.send_text(chat_id, "No quick-switch models. Use /model <n> to switch card.")
          return
        end

        quick = Clacky::Providers.models(provider_id)
        if idx < 0 || idx >= quick.length
          adapter.send_text(chat_id, "Invalid s#{idx + 1}. Use /model to see quick-switch list.")
          return
        end

        agent.set_session_sub_model(quick[idx])
        new_info = agent.current_model_info
        adapter.send_text(chat_id, "Switched to #{new_info&.dig(:sub_model) || new_info&.dig(:model)}.")
      end

      def switch_model_by_name(adapter, chat_id, agent, name)
        info = agent.current_model_info
        provider_id = Clacky::Providers.find_by_base_url(info&.dig(:base_url))

        unless provider_id
          adapter.send_text(chat_id, "Current card has no quick-switch models. Use /model <n> to switch card.")
          return
        end

        allowed = Clacky::Providers.models(provider_id)
        if allowed.empty?
          adapter.send_text(chat_id, "No quick-switch models available. Use /model <n> to switch card.")
          return
        end

        # Clear override
        if name =~ /\A(off|clear|none)\z/i
          agent.set_session_sub_model(nil)
          new_info = agent.current_model_info
          adapter.send_text(chat_id, "Back to card default (#{new_info&.dig(:model)}).")
          return
        end

        unless allowed.include?(name)
          adapter.send_text(chat_id, "'#{name}' not available. Use /model to see quick-switch list.")
          return
        end

        agent.set_session_sub_model(name)
        new_info = agent.current_model_info
        adapter.send_text(chat_id, "Switched to #{new_info&.dig(:sub_model) || new_info&.dig(:model)}.")
      end

      def handle_skills_command(adapter, event)
        chat_id    = event[:chat_id]
        session_id = resolve_session(event)

        unless session_id
          adapter.send_text(chat_id, "No session bound. Send any message to auto-create one first.")
          return
        end

        session = @registry.get(session_id)
        agent = session&.dig(:agent)
        unless agent
          adapter.send_text(chat_id, "Session not ready.")
          return
        end

        skills = agent.skill_loader.user_invocable_skills(agent.agent_profile)
          .reject { |s| s.source == :default }
          .first(10)
        if skills.empty?
          adapter.send_text(chat_id, "No skills available.")
          return
        end

        lines = skills.each_with_index.map do |s, i|
          desc = s.description.to_s.strip
          desc = desc.empty? ? "(no description)" : desc.length > 50 ? "#{desc[0..49]}..." : desc
          "#{i + 1}. #{s.name} - #{desc}"
        end
        adapter.send_text(chat_id, "Skills:\n#{lines.join("\n")}")
      end

      def resolve_session(event)
        key = channel_key(event)

        # Resolve order per session:
        #   1. explicit in-memory channel_keys (set by /bind or auto_create_session)
        #   2. fallback to persisted agent.channel_info for evicted channel sessions
        #      (process restart with in-memory channel_keys lost)
        #
        # /bind and /unbind keep agent.channel_info strictly in sync with channel_keys
        # (see handle_bind / handle_unbind), so the two sources never disagree on the
        # same key for two different sessions — a single pass is sufficient.
        @registry.list(archived: nil).each do |summary|
          found = nil
          @registry.with_session(summary[:id]) { |s| found = s[:channel_keys]&.include?(key) }
          return summary[:id] if found

          next unless summary[:source] == "channel"
          next unless @registry.ensure(summary[:id])
          agent = nil
          @registry.with_session(summary[:id]) { |s| agent = s[:agent] }
          next unless agent&.channel_info
          next unless channel_key_from_info(agent.channel_info) == key
          bind_key_to_session(key, summary[:id])
          return summary[:id]
        end

        nil
      rescue StandardError => e
        Clacky::Logger.error("[ChannelManager] Session resolve failed: #{e.message}")
        nil
      end

      def auto_create_session(adapter, event)
        key      = channel_key(event)
        platform = event[:platform].to_s
        name     = session_name_for(adapter, platform)
        session_id = @session_builder.call(name: name, source: :channel)
        bind_key_to_session(key, session_id)

        # Create a long-lived ChannelUIController for this session and subscribe it
        # to the session's WebUIController. It stays for the session's full lifetime
        # so all events (agent output, errors, status) flow through web_ui → channel_ui.
        channel_ui = ChannelUIController.new(event, -> { adapter_for(event[:platform], event[:channel_instance_id]) }, -> { @channel_config.status_messages_enabled? }, -> { @channel_config.process_messages_enabled? }, -> { @channel_config.progress_cards_enabled? })
        @registry.with_session(session_id) do |s|
          s[:ui]&.subscribe_channel(channel_ui)
          s[:channel_ui] = channel_ui
        end

        Clacky::Logger.info("[ChannelManager] Auto-created session #{session_id[0, 8]} for #{key}")
        session_id
      end

      # Channel sessions are titled with the channel instance's display name
      # (as configured in 频道管理 › 已接入), e.g. "公司微信", so the sidebar
      # matches what the user sees in channel settings. Sessions are allowed to
      # share a title — distinguishing them by number is not wanted.
      # Falls back to the legacy "platform-N" numbering when the instance has
      # no name (fresh install, or an instance never renamed).
      private def session_name_for(adapter, platform)
        label = adapter.respond_to?(:instance_name) ? adapter.instance_name.to_s.strip : ""
        return label unless label.empty?

        next_session_name(platform)
      end

      # Channel session names resume from the highest "platform-N" already on
      # disk. Counters are process-local, so without this seed a restart restarts
      # numbering at 1 and produces duplicate names (e.g. two "weixin-1" rows).
      private def next_session_name(platform)
        @mutex.synchronize do
          @session_counters[platform] ||= highest_session_number(platform)
          @session_counters[platform] += 1
          "#{platform}-#{@session_counters[platform]}"
        end
      end

      private def highest_session_number(platform)
        prefix = "#{platform}-"
        @registry.list(archived: nil).map do |summary|
          name = summary[:name].to_s
          next unless name.start_with?(prefix)

          tail = name[prefix.length..]
          tail.to_i if tail.match?(/\A\d+\z/)
        end.compact.max || 0
      end

      # Retrieve the ChannelUIController bound to a session (if any).
      def channel_ui_for_session(session_id)
        result = nil
        @registry.with_session(session_id) { |s| result = s[:channel_ui] }
        result
      end

      # Make sure session has a ChannelUIController subscribed to its WebUIController.
      # Needed both at startup (for restored sessions) and after a session is evicted
      # from memory and rebuilt by SessionRegistry#ensure (which drops :ui/:channel_ui).
      def ensure_channel_ui_subscribed(session_id, event)
        needs_attach = false
        @registry.with_session(session_id) do |s|
          needs_attach = s[:ui] && s[:channel_ui].nil?
        end
        return unless needs_attach

        channel_ui = ChannelUIController.new(event, -> { adapter_for(event[:platform], event[:channel_instance_id]) }, -> { @channel_config.status_messages_enabled? }, -> { @channel_config.process_messages_enabled? }, -> { @channel_config.progress_cards_enabled? })
        @registry.with_session(session_id) do |s|
          next unless s[:ui] && s[:channel_ui].nil?
          s[:ui].subscribe_channel(channel_ui)
          s[:channel_ui] = channel_ui
        end
      end

      def web_ui_for_session_diag(session_id)
        result = nil
        @registry.with_session(session_id) do |s|
          ui = s[:ui]
          result = if ui.respond_to?(:channel_subscribed?)
            ui.instance_variable_get(:@channel_subscribers)&.size || 0
          else
            -1
          end
        end
        result
      end

      # Clear a stale agent.channel_info for `key` across every session except
      # `keep_session_id`. Every inbound message stamps channel_info onto the
      # bound agent (see route_message), so switching bindings leaves the field
      # behind on older sessions. Those leftovers are what restore_channel_bindings
      # reads at startup, letting an abandoned session silently reclaim the key.
      # The on-disk summary is authoritative here, so sessions evicted from
      # memory are cleaned too — which is exactly the case /bind used to miss.
      def clear_channel_info_for_key(key, keep_session_id: nil)
        @registry.list(limit: nil, archived: nil).each do |summary|
          next if summary[:id] == keep_session_id

          info = summary[:channel_info]
          next unless info.is_a?(Hash) && info[:platform] && info[:user_id] && info[:chat_id]
          next unless channel_key_from_info(info) == key
          next unless @registry.ensure(summary[:id])

          cleared = nil
          @registry.with_session(summary[:id]) do |s|
            agent = s[:agent]
            next unless agent&.channel_info && channel_key_from_info(agent.channel_info) == key

            agent.channel_info = nil
            cleared = agent
          end
          next unless cleared

          # Flush outside with_session: the registry mutex must not be held across file IO.
          @persist_session&.call(cleared)
          Clacky::Logger.info("[ChannelManager] Cleared stale channel_info #{key} from session #{summary[:id][0, 8]}")
        end
      end

      def bind_key_to_session(key, session_id)
        @registry.list(archived: nil).each do |summary|
          @registry.with_session(summary[:id]) { |s| s[:channel_keys]&.delete(key) }
        end
        @registry.with_session(session_id) do |s|
          s[:channel_keys] ||= Set.new
          s[:channel_keys].add(key)
        end
      end

      def list_sessions(adapter, chat_id)
        sessions = @registry.list.first(5)
        if sessions.empty?
          adapter.send_text(chat_id, "No sessions available.")
          return
        end
        lines = sessions.each_with_index.map do |s, i|
          name = s[:name].to_s.empty? ? "(unnamed)" : s[:name]
          time = s[:updated_at].to_s[5, 11]&.tr("T", " ") || "-"
          "#{i + 1}. `#{s[:id][0, 8]}` #{name} (#{s[:status]}) #{time}"
        end
        adapter.send_text(chat_id, "Recent sessions:\n#{lines.join("\n")}\n\nUse `/bind <n>` to switch.")
      end

      DEDUP_WINDOW = 2.0  # seconds; identical messages on the same channel within this window are dropped

      # Enqueue a group-chat message when the session is running. The queued
      # card is created first (outside the registry lock: it performs network
      # I/O and must not block other sessions), then the status check and
      # enqueue happen under the registry lock so they are atomic with the task
      # worker's take-pending + status transition — otherwise a message could
      # be enqueued right after the worker decided the queue was empty and the
      # session went idle, stranding it forever. The queued entry carries its
      # card (and chat context) so the worker adopts that exact card when it
      # starts; if the session stopped running in the meantime the entry is
      # left for the normal path and the prepared card context is returned so
      # that path adopts it instead of sending a second card.
      # Returns true when the message was queued, false when the caller should
      # continue with the normal (start/interrupt) path without a card, or the
      # prepared card context (Hash) when that path should adopt it.
      def queue_group_message(adapter, event, session_id, session, text, files)
        return false unless session[:status] == :running

        channel_ui = channel_ui_for_session(session_id)
        card_context = nil
        begin
          card_context = channel_ui ? channel_ui.prepare_queued_card(event) : nil
          prompt = build_prompt_with_context(event, text)
          entry_id = nil
          queued = false
          msg_created_at = Time.now.to_f
          @registry.with_session(session_id) do |s|
            next unless s[:status] == :running

            entry_id = s[:agent].enqueue_input(prompt, files: files, display_text: text,
                                               source: :channel, created_at: msg_created_at,
                                               channel_context: card_context)
            queued = true
          end
          unless queued
            # The session stopped running before the enqueue landed. Hand the
            # card back so the normal path adopts it as the task's card.
            return card_context || false
          end

          Clacky::Logger.info("[ChannelManager] Group message queued session=#{session_id[0, 8]} entry=#{entry_id}")
          true
        rescue StandardError => e
          # The card was already sent. Do not lose the message — fall through
          # to the normal path so the user gets an answer (or the usual
          # interrupt flow), reusing the prepared card when there is one.
          Clacky::Logger.warn("[ChannelManager] Failed to queue group message: #{e.message}")
          card_context || false
        end
      end

      # Feed a direct-chat message into the running task as steering input.
      # The agent folds it into the next LLM turn of the same task, so the
      # user gets one reply and one thinking placeholder. If the steering
      # window already closed, enqueue_input demotes the entry to a queued
      # turn that the task worker drains, so the message is never dropped.
      # Returns false when the session stopped running before the enqueue.
      private def append_to_running_task(session_id, event, text, files)
        prompt = build_prompt_with_context(event, text)
        msg_created_at = Time.now.to_f
        entry_id = nil
        @registry.with_session(session_id) do |s|
          next unless s[:status] == :running

          entry_id = s[:agent].enqueue_input(prompt, files: files, display_text: text,
                                             source: :channel, created_at: msg_created_at,
                                             delivery: "steer")
        end
        return false unless entry_id

        Clacky::Logger.info("[ChannelManager] Steered running task session=#{session_id[0, 8]} entry=#{entry_id}")
        true
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelManager] Failed to steer running task: #{e.message}")
        false
      end

      private def duplicate_message?(event, text, files)
        key    = channel_key(event)
        # In group chats different people often ask the exact same question
        # within the dedup window; scope the digest by sender there so only
        # one person's own repeat is dropped.
        sender = event[:chat_type] == :group ? event[:user_id] : nil
        digest = [sender, text, files.map { |f| f.is_a?(Hash) ? f[:name] : f.to_s }].hash
        now    = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        @dedup_mutex.synchronize do
          prev_digest, prev_time = @last_message[key]
          @last_message[key] = [digest, now]
          !prev_digest.nil? && prev_digest == digest && (now - prev_time) < DEDUP_WINDOW
        end
      end

      def channel_key(event)
        prefix = channel_key_prefix(event[:platform], event[:channel_instance_id])
        case @binding_mode
        when :chat      then "#{prefix}:chat:#{event[:chat_id]}"
        when :user      then "#{prefix}:user:#{event[:user_id]}"
        else # :chat_user
          "#{prefix}:chat:#{event[:chat_id]}:user:#{event[:user_id]}"
        end
      end

      def channel_key_from_info(channel_info)
        prefix   = channel_key_prefix(channel_info[:platform], channel_info[:channel_instance_id])
        chat_id  = channel_info[:chat_id].to_s
        user_id  = channel_info[:user_id].to_s
        case @binding_mode
        when :chat      then "#{prefix}:chat:#{chat_id}"
        when :user      then "#{prefix}:user:#{user_id}"
        else # :chat_user
          "#{prefix}:chat:#{chat_id}:user:#{user_id}"
        end
      end

      # The first (default) instance keeps the historical key format
      # "feishu:chat:xxx"; extra instances use "feishu#work:chat:xxx" so two
      # apps of the same platform never share a binding.
      private def channel_key_prefix(platform, instance_id)
        platform = platform.to_s
        id = instance_id.to_s
        return platform if id.empty? || id == ChannelConfig::DEFAULT_INSTANCE_ID
        "#{platform}##{id}"
      end

      # Strip the platform/instance prefix from a channel key, returning the
      # binding payload ("chat:..." / "user:..."). nil when the key belongs to
      # another platform or instance.
      private def channel_key_payload(key, platform, instance_id)
        platform = platform.to_s
        if instance_id.nil? || instance_id.to_s.empty?
          if key.start_with?("#{platform}:")
            key.sub("#{platform}:", "")
          elsif key.start_with?("#{platform}#")
            key.sub("#{platform}#", "").split(":", 2)[1]
          end
        else
          prefix = "#{channel_key_prefix(platform, instance_id)}:"
          key.sub(prefix, "") if key.start_with?(prefix)
        end
      end

      private def instance_label(platform, instance_id = nil)
        id = instance_id.to_s
        return ":#{platform}" if id.empty? || id == ChannelConfig::DEFAULT_INSTANCE_ID
        ":#{platform}##{id}"
      end

      private def adapter_label(adapter)
        instance_label(adapter.platform_id, adapter.instance_id)
      end

      private def adapter_thread_name(platform, instance_id)
        id = instance_id.to_s
        return "channel-#{platform}" if id.empty? || id == ChannelConfig::DEFAULT_INSTANCE_ID
        "channel-#{platform}-#{id}"
      end

      private def extract_channel_info(event)
        {
          platform: event[:platform],
          channel_instance_id: event[:channel_instance_id],
          user_id:  event[:user_id],
          chat_id:  event[:chat_id]
        }
      end

      # Extract the chat_id from the remainder of a channel_key (after removing "platform:" prefix).
      #
      # Possible formats:
      #   "chat:CHAT_ID:user:USER_ID"  → CHAT_ID  (chat_user mode)
      #   "chat:CHAT_ID"               → CHAT_ID  (chat mode)
      #   "user:USER_ID"               → USER_ID  (user mode — use user_id as fallback)
      #
      # For Feishu/WeCom send_text, the chat_id is what's needed as receive_id.
      private def extract_chat_id(remainder)
        if remainder.start_with?("chat:")
          # "chat:CHAT_ID:user:USER_ID" or "chat:CHAT_ID"
          after_chat = remainder.sub("chat:", "")
          # If there's a ":user:" segment, strip it and everything after
          idx = after_chat.index(":user:")
          idx ? after_chat[0...idx] : after_chat
        elsif remainder.start_with?("user:")
          # user-only mode: no chat_id available, use user_id
          remainder.sub("user:", "")
        else
          remainder
        end
      end

      def restore_channel_bindings
        bound_keys = Set.new
        restored_count = 0
        @registry.list(limit: nil, archived: nil).each do |summary|
          info = summary[:channel_info]
          next unless info.is_a?(Hash) && info[:platform] && info[:user_id] && info[:chat_id]

          @registry.ensure(summary[:id])
          agent = nil
          @registry.with_session(summary[:id]) { |s| agent = s[:agent] }
          next unless agent&.channel_info

          info = agent.channel_info
          next unless info[:platform] && info[:user_id] && info[:chat_id]

          key = channel_key_from_info(info)

          # Arbitrate first: skip duplicate keys before attaching any channel_ui.
          # Attaching channel_ui to a loser session would leave an orphan in its
          # web_ui subscriber list (it cannot be detached later), which a subsequent
          # /bind onto that session would then double up — causing duplicate broadcasts.
          next unless bound_keys.add?(key)
          bind_key_to_session(key, summary[:id])

          event = { platform: info[:platform], channel_instance_id: info[:channel_instance_id], chat_id: info[:chat_id] }
          ensure_channel_ui_subscribed(summary[:id], event)

          Clacky::Logger.info("[ChannelManager] Restored channel binding #{key} -> session #{summary[:id][0, 8]}")
          restored_count += 1
        end
        Clacky::Logger.info("[ChannelManager] Restored #{restored_count} channel binding(s)") if restored_count > 0
      end

      def safe_stop_adapter(adapter)
        adapter.stop
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelManager] Error stopping #{adapter.platform_id}: #{e.message}")
      end

      # Prepend sender identity and optional group chat history to the user's message.
      # Returns the original text unchanged when there is no extra context.
      private def build_prompt_with_context(event, text)
        Clacky::Utils::ChannelPrompt.build(text, sender: event[:user_id].to_s, history: event[:group_history],
                                                 notices: event[:context_notice])
      end
    end
  end
end
