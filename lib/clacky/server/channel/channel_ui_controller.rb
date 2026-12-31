# frozen_string_literal: true

require_relative "../../ui_interface"

module Clacky
  module Channel
    # ChannelUIController implements UIInterface for IM platform sessions.
    # It is registered as a subscriber on WebUIController so that every
    # agent output event is forwarded here and sent back to the IM platform.
    #
    # Design notes:
    # - Tool calls / results / diffs / token usage are intentionally suppressed
    #   to keep IM chat clean. Only high-signal events are forwarded.
    # - Buffering: file/shell previews accumulate in a buffer and are flushed
    #   as one message before the next assistant message, avoiding flooding.
    # - request_confirmation is not invoked directly on this class — the Web
    #   UI handles the blocking wait and only sends show_warning notifications.
    class ChannelUIController
      include Clacky::UIInterface

      BUFFER_FLUSH_SIZE = 5  # flush early when buffer is large
      PROCESS_STATUS_MAX_LENGTH = 240
      TERMINAL_PROGRESS_STATES = %i[waiting success failed interrupted].freeze

      # Phases wrap internal subagent runs (memory update, skill auto-evolution,
      # invoke_skill, parallel fan-out). The WebUI folds their output into cards,
      # but an IM chat has nothing to fold it into, so it must stay out of the
      # conversation: chores are silent, subagents keep interim narration (still
      # gated by process_messages) and drop only their final reply.
      CHORE_PHASE_KINDS = %w[memory_update skill_evolution].freeze
      SUBAGENT_PHASE_KINDS = %w[subagent fanout_subagent].freeze

      attr_reader :platform, :chat_id

      # @param event   [Hash]          inbound IM event
      # @param adapter_resolver [Proc]  callable returning the current live adapter for this platform.
      #   Using a resolver (instead of caching the adapter instance) ensures that after
      #   reload_platform replaces an adapter, in-flight sessions automatically pick up the
      #   new one — no swap/patch needed.
      # @param status_messages_resolver [Proc] callable returning true/false — whether
      #   process-status messages ("Thinking...", "Done") should be sent. Resolved
      #   per call so config changes apply without rebuilding this controller.
      # @param process_messages_resolver [Proc] callable returning true/false — whether
      #   tool-process messages (interim narration, file/shell previews) should be
      #   sent. Resolved per call so config changes apply without rebuilding.
      # @param progress_cards_resolver [Proc] callable returning true/false — whether
      #   a task may use a live-updating progress card. Read once per task in
      #   #start_task so toggling mid-task never strands a half-updated card.
      def initialize(event, adapter_resolver, status_messages_resolver = nil, process_messages_resolver = nil, progress_cards_resolver = nil)
        @platform                 = event[:platform]
        @chat_id                  = event[:chat_id]
        @message_id               = event[:message_id]  # original message to reply under
        @adapter_resolver         = adapter_resolver
        @status_messages_resolver = status_messages_resolver
        @process_messages_resolver = process_messages_resolver
        @progress_cards_resolver  = progress_cards_resolver
        @buffer                   = []
        @mutex                    = Mutex.new
        @progress_mutex           = Mutex.new
        @progress_id              = nil
        @progress_chat_id         = nil
        @progress_state           = nil
        @progress_history         = []
        @chat_type                = event[:chat_type]
        @user_id                  = event[:user_id]
        @queued_cards             = {}
      end

      # Update the reply context for the current inbound message.
      # Called at the start of each route_message so replies are threaded correctly.
      # Also updates chat_id — a session may span multiple chats (e.g. same user
      # in both a direct message and a group), and each inbound event dictates
      # where outbound replies should be routed.
      # @param event [Hash] inbound event with :message_id and :chat_id
      def update_message_context(event)
        @mutex.synchronize do
          @message_id = event[:message_id]
          @chat_id    = event[:chat_id] if event[:chat_id]
          @chat_type  = event[:chat_type] if event[:chat_type]
          @user_id    = event[:user_id] if event[:user_id]
        end
      end

      # Send a "queued" progress card for a group message that will wait behind
      # the current task. Cards are keyed by the queued entry id so several
      # people can queue at once; the card is adopted as the active progress
      # card when its entry starts running (see #show_queued_input_started).
      # Returns the channel_context hash to attach to the queued entry, or nil
      # when progress cards are unavailable.
      def prepare_queued_card(event)
        return nil unless status_messages? && progress_cards?

        adapter = @adapter_resolver.call
        return nil unless progress_updates_supported?(adapter)

        chat_id = event[:chat_id]
        result = adapter.send_progress(chat_id, queued_progress_text, reply_to: event[:message_id], state: :queued)
        progress_id = result && (result[:progress_id] || result["progress_id"] ||
          result[:message_id] || result["message_id"])
        if progress_id.to_s.empty?
          Clacky::Logger.warn("[ChannelUI] queued card did not return a progress_id", platform: @platform)
          return nil
        end

        card = {
          progress_id: progress_id,
          chat_id: chat_id,
          message_id: event[:message_id],
          chat_type: event[:chat_type],
          user_id: event[:user_id]
        }
        @mutex.synchronize { @queued_cards[progress_id] = card }
        card
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelUI] queued card failed", platform: @platform, error: e)
        nil
      end

      # === Output display ===

      # Start one low-frequency progress message for the current task. Platforms
      # without progress updates retain the existing standalone "Thinking..." UX.
      def start_task(reply_to: :context, chat_type: nil)
        reset_progress
        return false unless status_messages?

        adapter = @adapter_resolver.call
        unless progress_cards? && progress_updates_supported?(adapter)
          send_text(plain_text(progress_text("thinking")), reply_to: nil)
          return false
        end

        chat_id, context_reply_to = @mutex.synchronize { [@chat_id, @message_id] }
        reply_to = context_reply_to if reply_to == :context
        @chat_type = chat_type if chat_type
        result = adapter.send_progress(chat_id, progress_text("thinking"), reply_to: reply_to, state: :running)
        progress_id = result && (result[:progress_id] || result["progress_id"] ||
          result[:message_id] || result["message_id"])
        raise "Progress message did not return a progress_id" if progress_id.to_s.empty?

        @progress_mutex.synchronize do
          @progress_id = progress_id
          @progress_chat_id = chat_id
          @progress_state = :thinking
        end
        true
      rescue StandardError => e
        reset_progress
        Clacky::Logger.warn("[ChannelUI] progress card start failed", platform: @platform, error: e)
        send_text(plain_text(progress_text("thinking")), reply_to: nil)
        false
      end

      # Close and forget a queued card that was prepared but whose message was
      # not queued after all (e.g. the session turned idle before enqueueing).
      def discard_queued_card(progress_id)
        return if progress_id.to_s.empty?

        card = take_queued_card(progress_id)
        return unless card

        adapter = @adapter_resolver.call
        return unless progress_updates_supported?(adapter)

        adapter.update_progress(card[:chat_id], card[:progress_id], Clacky::I18n.translations("channel.progress.task_interrupted"),
                                state: :interrupted)
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelUI] discard queued card failed", platform: @platform, error: e)
      end

      # A queued input is about to run. Makes it the active task context: the
      # queued card created in #prepare_queued_card (if any) becomes the active
      # progress card and flips to "thinking"; otherwise a fresh card is sent.
      def show_queued_input_started(entry, channel_context: nil)
        ctx = normalize_channel_context(channel_context)
        chat_id = ctx[:chat_id]
        message_id = ctx[:message_id]
        chat_type = ctx[:chat_type]

        if chat_id
          @mutex.synchronize do
            @chat_id = chat_id
            @message_id = message_id if message_id
            @chat_type = chat_type if chat_type
            @user_id = ctx[:user_id]
          end
        else
          # No context means the owner is unknown; drop the previous user so
          # the question card falls back to chat-wide expiry.
          @mutex.synchronize { @user_id = nil }
        end

        card = ctx[:progress_id] ? take_queued_card(ctx[:progress_id]) : nil
        # A card prepared for a group message carries its own reply context.
        if card && card[:chat_id]
          @mutex.synchronize do
            @chat_id = card[:chat_id]
            @message_id = card[:message_id] if card[:message_id]
            @chat_type = card[:chat_type] if card[:chat_type]
            @user_id = card[:user_id]
          end
        end
        if card
          adopted = adopt_queued_card(card)
          return true if adopted
        end

        # No prepared card (cards disabled, creation failed or raced): fall
        # back to the normal task start.
        start_task(reply_to: nil)
      end

      # Mark an active task as interrupted. Returns true only when an in-place
      # progress update replaced the need for a separate interruption message.
      def interrupt_task
        update_active_progress(progress_text("task_interrupted"), state: :interrupted)
      end

      # Forward WebUI user messages to the IM channel so both sides stay in sync.
      # Prefixed with the product/user context so it's clear who sent it.
      def show_user_message(content)
        return if content.nil? || content.to_s.strip.empty?

        # Detach a finished progress card so this web turn's reply isn't swallowed (#603).
        reset_progress if progress_finished?

        send_text("[USER] #{content}")
      end

      def show_assistant_message(content, files:, interim: false, created_at: nil)
        return if internal_phase_message?(interim)

        if interim
          # Intermediate narration before a tool call. Suppressed unless
          # tool-process messages are enabled; flush pending previews first
          # so narration and its preceding previews stay in order.
          return unless process_messages?

          flush_buffer
          text = sanitize_outbound_text(content)
          send_text(text) unless text.empty? || present_process_content(text)
          return
        end

        flush_buffer
        Clacky::Logger.info("[ChannelUI] show_assistant_message files=#{files.size} content_len=#{content.to_s.length}")
        # Strip file:// markdown links from the text sent to IM channels —
        # the actual files are delivered via send_file() below, so the
        # raw markdown links would just be noise in the chat.
        text = sanitize_outbound_text(content, remove_file_links: true)
        unless text.empty?
          delivered = finalize_progress(text, state: :success)
          send_text(text) unless delivered
        end
        flush_adapter_pending
        files.each do |f|
          Clacky::Logger.info("[ChannelUI] sending file path=#{f[:path].inspect} name=#{f[:name].inspect}")
          send_file(f[:path], f[:name])
        end
      end

      # WebUIController forwards phase boundaries to channel subscribers in the
      # thread running the subagent. Track the nesting per thread so
      # #show_assistant_message can tell internal output from the answer.
      def phase_start(kind:, label: nil, concurrent: false)
        stack = (Thread.current[:clacky_channel_phase_kinds] ||= [])
        stack.push(kind.to_s)
        SecureRandom.uuid
      end

      def phase_end(phase_id, summary: nil)
        stack = Thread.current[:clacky_channel_phase_kinds]
        stack.pop if stack && !stack.empty?
      end

      private def internal_phase_message?(interim)
        stack = Thread.current[:clacky_channel_phase_kinds]
        return false if stack.nil? || stack.empty?
        return true if stack.any? { |kind| CHORE_PHASE_KINDS.include?(kind) }

        !interim && stack.any? { |kind| SUBAGENT_PHASE_KINDS.include?(kind) }
      end

      def show_tool_call(name, args)
        # ask_user is the one tool that must reach the user: the agent stops and
        # waits for an answer, so swallowing it leaves the chat silently stuck.
        # Sent unconditionally — it is a question, not process noise, so the
        # process-messages toggle must not gate it.
        if Clacky::Tools::AskUser.feedback_tool?(name)
          args_data = args.is_a?(String) ? (JSON.parse(args) rescue args) : args
          questions = Clacky::Tools::AskUser.normalize_questions(args_data)
          return if questions.empty?

          context = args_data.is_a?(Hash) ? (args_data[:context] || args_data["context"]).to_s : ""
          flush_buffer
          unless send_questions(questions, context)
            send_text(Clacky::Tools::AskUser.render_text(questions, context))
          end
          return
        end

        mark_task_working unless present_process_status(tool_progress_message(name))
      end

      def show_tool_result(result, ui: nil)
        # Suppress — too noisy for IM
      end

      def show_tool_error(error)
        msg = error.is_a?(Exception) ? error.message : error.to_s
        send_text("Tool error: #{msg}")
      end

      def show_tool_args(formatted_args)
        # Suppress
      end

      def show_file_write_preview(path, is_new_file:)
        action = is_new_file ? "create" : "overwrite"
        buffer_line("#{action}: #{path}")
      end

      def show_file_edit_preview(path)
        buffer_line("edit: #{path}")
      end

      def show_shell_preview(command)
        buffer_line("$ #{command}")
      end

      def show_file_error(error_message)
        send_text("File error: #{error_message}")
      end

      def show_diff(old_content, new_content, max_lines: 50)
        # Diffs are too verbose for IM — suppress
      end

      def show_token_usage(token_data)
        # Suppress
      end

      def show_complete(iterations:, cost:, duration: nil, cache_stats: nil, awaiting_user_feedback: false, cost_source: nil, task_id: nil)
        flush_buffer
        return unless status_messages?

        if awaiting_user_feedback
          return if finalize_progress(progress_text("waiting_response"), state: :waiting)
        end

        # The reply itself is the completion signal. Only settle a card that is
        # still running — tasks whose last step produced no answer — without
        # overwriting whatever it already shows.
        return if progress_finished?

        update_active_progress(progress_text("status.success"), state: :success, include_history: true)
        flush_adapter_pending
      end

      def append_output(content)
        return if content.nil? || content.to_s.strip.empty?

        send_text(content)
      end

      # === Status messages ===

      def show_info(message, prefix_newline: true)
        # Suppress informational noise in IM
      end

      def show_warning(message)
        send_text("Warning: #{message}")
      end

      def show_error(message, code: nil, top_up_url: nil, raw_message: nil)
        text = Clacky::I18n.localized do |locale|
          error = Clacky::I18n.translate(locale, "channel.progress.error", message: message)
          top_up_url ? "#{error}\n#{top_up_url}" : error
        end
        send_text(plain_text(text)) unless finalize_progress(text, state: :failed)
      end

      def show_success(message)
        send_text(message)
      end

      def log(message, level: :info)
        # Suppress
      end

      # === Progress ===

      def show_progress(message = nil, prefix_newline: true, output_buffer: nil)
        # Suppress — progress spinner has no IM equivalent
      end

      # === State updates (no-ops for IM) ===

      def update_sessionbar(tasks: nil, cost: nil, cost_source: nil, status: nil, latency: nil); end
      def update_todos(todos); end
      def set_working_status; end
      def set_idle_status; end

      # === Blocking interaction ===
      # Not called directly — WebUIController handles the blocking wait
      # and only notifies IM via show_warning. Implemented as auto-approve
      # as a safety fallback in case this is ever called directly.
      def request_confirmation(message, default: true)
        send_text("Confirmation requested (auto-approved): #{message}")
        default
      end

      # === Input control / lifecycle (no-ops) ===

      def clear_input; end
      def set_input_tips(message, type: :info); end
      def stop; end

      # Extension events arrive via WebUIController#emit. Only the advisor
      # recommendations matter in IM: they follow an answer, so they are sent
      # as a suggestion card (or a plain-text list) the user can tap to send
      # the question as their next message.
      def emit(type, **data)
        return unless type.to_s == "ext.advisor.recommendations"

        options = normalize_suggestions(data[:options] || data["options"])
        return if options.empty?

        flush_buffer
        unless send_suggestions(options)
          send_text(render_suggestions(options))
        end
      end


      def send_text(text, reply_to: @message_id)
        text = sanitize_outbound_text(text)
        return if text.empty?

        adapter = @adapter_resolver.call
        unless adapter
          Clacky::Logger.warn("[ChannelUI] send_text: no live adapter for :#{@platform}")
          return nil
        end
        adapter.send_text(@chat_id, text, reply_to: reply_to)
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelUI] send_text failed", platform: @platform, chat_id: @chat_id, error: e)
        nil
      end

      # Ask through a native interactive card when the platform has one.
      # @return [Boolean] false when the caller must fall back to plain text
      private def send_questions(questions, context)
        adapter = @adapter_resolver.call
        return false unless adapter.respond_to?(:send_questions)

        chat_id, message_id, chat_type, user_id = @mutex.synchronize { [@chat_id, @message_id, @chat_type, @user_id] }
        options = { context: context, reply_to: message_id }
        options[:chat_type] = chat_type if chat_type
        options[:user_id] = user_id if user_id
        !adapter.send_questions(chat_id, questions, **options).nil?
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelUI] send_questions failed", platform: @platform, error: e)
        false
      end

      # Advisor options arrive from a hook, so the keys may be symbols or
      # strings. Keep at most three usable entries and drop anything malformed.
      private def normalize_suggestions(list)
        return [] unless list.is_a?(Array)

        list.each_with_object([]) do |entry, out|
          next unless entry.is_a?(Hash)

          action = (entry[:action] || entry["action"]).to_s.strip
          next if action.empty?

          reason = (entry[:reason] || entry["reason"]).to_s.strip
          out << { action: action, reason: reason }
          break out if out.size >= 3
        end
      end

      # Send suggestions as a native card when the platform has one.
      # @return [Boolean] false when the caller must fall back to plain text
      private def send_suggestions(options)
        adapter = @adapter_resolver.call
        return false unless adapter.respond_to?(:send_suggestions)

        chat_id, message_id, chat_type, user_id = @mutex.synchronize { [@chat_id, @message_id, @chat_type, @user_id] }
        send_options = { reply_to: message_id }
        send_options[:chat_type] = chat_type if chat_type
        send_options[:user_id] = user_id if user_id
        !adapter.send_suggestions(chat_id, options, **send_options).nil?
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelUI] send_suggestions failed", platform: @platform, error: e)
        false
      end

      # Plain-text fallback for platforms without interactive cards.
      private def render_suggestions(options)
        lines = [plain_text(Clacky::I18n.translations("channel.advisor.title"))]
        options.each do |opt|
          line = "- #{opt[:action]}"
          line += " · #{opt[:reason]}" unless opt[:reason].empty?
          lines << line
        end
        lines.join("\n")
      end

      def send_file(path, name = nil)
        adapter = @adapter_resolver.call
        unless adapter
          Clacky::Logger.warn("[ChannelUI] send_file: no live adapter for :#{@platform}")
          return nil
        end
        if adapter.respond_to?(:send_file)
          adapter.send_file(@chat_id, path, name: name)
        else
          # Fallback for adapters that don't support file sending
          send_text("File: #{name || File.basename(path)}\n#{path}")
        end
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelUI] send_file failed (#{@platform}/#{@chat_id}): #{e.message}")
        send_text("Failed to send file: #{File.basename(path)}\nError: #{e.message}")
      end

      private def status_messages?
        @status_messages_resolver ? @status_messages_resolver.call : false
      end

      private def process_messages?
        @process_messages_resolver ? @process_messages_resolver.call : false
      end

      private def progress_cards?
        @progress_cards_resolver ? @progress_cards_resolver.call : true
      end

      private def progress_updates_supported?(adapter)
        adapter && adapter.respond_to?(:supports_progress_updates?) &&
          adapter.supports_progress_updates? &&
          adapter.respond_to?(:send_progress) && adapter.respond_to?(:update_progress)
      end

      private def mark_task_working
        progress_id = nil
        @progress_mutex.synchronize do
          progress_id = @progress_id if @progress_state == :thinking
        end
        return false unless progress_id

        update_active_progress(progress_text("working"), state: :working)
      end

      # Route compact process signals into the active progress card. Returning
      # false lets callers retain the existing standalone-message behavior on
      # adapters (or configurations) without an active progress message.
      private def present_process_status(text)
        return false unless process_messages?
        # Once the card has reached a terminal state, delayed process events
        # belong to the completed task and must not leak out as new messages.
        return true if progress_finished?

        status = text.is_a?(Hash) ? text : compact_process_status(text)
        return false if status.empty?

        update_active_progress(status, state: :working)
      end

      private def present_process_content(text)
        return false unless process_messages?
        return true if progress_finished?

        content = sanitize_outbound_text(text)
        return false if content.empty?

        update_active_progress(
          progress_text("working"),
          state: :working,
          content: content,
          history_entry: content
        )
      end

      private def compact_process_status(text)
        status = sanitize_outbound_text(text).gsub(/\s+/, " ")
        return status if status.length <= PROCESS_STATUS_MAX_LENGTH

        "#{status[0, PROCESS_STATUS_MAX_LENGTH - 3]}..."
      end

      private def tool_progress_message(name)
        tool = name.to_s.downcase
        # Unknown tools (extension tools in particular) must not leak their
        # name into an IM card, so they share one generic "working" status.
        return progress_text("working") unless Clacky::I18n::PROGRESS_TOOLS.include?(tool)

        Clacky::I18n.tool_progress_translations(tool)
      end

      private def progress_text(key)
        Clacky::I18n.translations("channel.progress.#{key}")
      end

      # Native progress cards render every translation at once; standalone
      # messages have no card to carry them, so they follow the server locale.
      private def plain_text(text)
        text.fetch(Clacky::I18n.locale) { text.fetch(Clacky::I18n::DEFAULT_LOCALE) }
      end

      # @return [Boolean] true only when this text was actually written into the
      #   progress card. A card that already reached a terminal state cannot
      #   carry anything else, so nothing was delivered here and callers must
      #   fall back to a standalone message — otherwise a second final message
      #   of the same turn (e.g. the answer the model produces after an
      #   ask_user countdown times out) is silently swallowed.
      private def finalize_progress(text, state:)
        return false if progress_finished?

        update_active_progress(
          text,
          state: state,
          content: text,
          include_history: true
        )
      end

      private def update_active_progress(
        text,
        state:,
        content: nil,
        history_entry: nil,
        include_history: false
      )
        @progress_mutex.synchronize do
          return false unless @progress_id && @progress_chat_id
          return false if TERMINAL_PROGRESS_STATES.include?(@progress_state)

          adapter = @adapter_resolver.call
          unless progress_updates_supported?(adapter)
            clear_progress_unlocked
            return false
          end

          next_history = @progress_history.dup
          next_history << history_entry if history_entry
          history = if (history_entry || include_history) && next_history.any?
            next_history.join("\n\n")
          end

          updated = adapter.update_progress(
            @progress_chat_id,
            @progress_id,
            text,
            state: state,
            content: content,
            history: history
          )
          unless updated
            if TERMINAL_PROGRESS_STATES.include?(state)
              clear_progress_unlocked
            else
              # A transient milestone failure should not discard the native
              # card session; the final reply may still update it successfully.
              @progress_state = state
            end
            return false
          end

          @progress_state = state
          @progress_history = next_history if history_entry
          true
        end
      rescue StandardError => e
        reset_progress
        Clacky::Logger.warn("[ChannelUI] progress card update failed", platform: @platform, error: e)
        false
      end

      private def queued_progress_text
        Clacky::I18n.localized do |locale|
          Clacky::I18n.translate(locale, "channel.progress.queued")
        end
      end

      # channel_context may arrive with symbol or string keys (e.g. after a
      # WebUI/serializer round trip), so normalize to symbols.
      private def normalize_channel_context(channel_context)
        return {} unless channel_context.is_a?(Hash)

        channel_context.each_with_object({}) { |(k, v), out| out[k.to_sym] = v }
      end

      private def take_queued_card(progress_id)
        @mutex.synchronize { @queued_cards.delete(progress_id) }
      end

      private def adopt_queued_card(card)
        adapter = @adapter_resolver.call
        return false unless progress_updates_supported?(adapter)

        updated = adapter.update_progress(
          card[:chat_id],
          card[:progress_id],
          progress_text("thinking"),
          state: :thinking,
          content: nil,
          history: nil
        )
        return false unless updated

        @progress_mutex.synchronize do
          @progress_id = card[:progress_id]
          @progress_chat_id = card[:chat_id]
          @progress_state = :thinking
          @progress_history = []
        end
        true
      rescue StandardError => e
        Clacky::Logger.warn("[ChannelUI] queued card adopt failed", platform: @platform, error: e)
        false
      end

      private def progress_finished?
        @progress_mutex.synchronize do
          !!(@progress_id && TERMINAL_PROGRESS_STATES.include?(@progress_state))
        end
      end

      private def reset_progress
        @progress_mutex.synchronize { clear_progress_unlocked }
      end

      private def clear_progress_unlocked
        @progress_id = nil
        @progress_chat_id = nil
        @progress_state = nil
        @progress_history = []
      end

      private def sanitize_outbound_text(text, remove_file_links: false)
        sanitized = text.to_s.gsub(/<think>[\s\S]*?<\/think>\n*/i, "")
        if remove_file_links
          # Balanced parentheses belong to the path, so a file named
          # 备份(旧).pdf is removed whole instead of leaving "(旧).pdf)" behind;
          # angle brackets are CommonMark's quoting for paths with spaces.
          # Both forms must still carry the scheme: normalization leaves every
          # other link untouched, so [site](<https://example.com>) is ordinary
          # text here rather than a file to strip.
          sanitized = sanitized.gsub(/!?\[[^\]]*\]\((?:<file:\/\/[^<>\n]+>|file:\/\/(?:[^()\n]|\([^()\n]*\))+)\)/, "")
        end
        sanitized.strip
      end

      def buffer_line(line)
        return unless process_messages?
        return if present_process_status(line)

        @mutex.synchronize do
          @buffer << line
          flush_buffer_unlocked if @buffer.size >= BUFFER_FLUSH_SIZE
        end
      end

      def flush_buffer
        @mutex.synchronize { flush_buffer_unlocked }
      end

      def flush_buffer_unlocked
        return if @buffer.empty?

        send_text(@buffer.join("\n"))
        @buffer.clear
      end

      def flush_adapter_pending
        adapter = @adapter_resolver.call
        adapter.flush_pending(@chat_id) if adapter&.respond_to?(:flush_pending)
      end
    end
  end
end
