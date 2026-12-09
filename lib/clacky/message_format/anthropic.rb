# frozen_string_literal: true

module Clacky
  module MessageFormat
    # Static helpers for Anthropic API message format.
    #
    # Responsibilities:
    #   - Identify Anthropic-style messages stored in @messages
    #   - Convert internal @messages → Anthropic API request body
    #   - Parse Anthropic API response → internal format
    #   - Format tool results for the next turn
    #
    # Internal @messages always use OpenAI-style canonical format:
    #   assistant tool_calls: { role: "assistant", tool_calls: [{id:, function:{name:,arguments:}}] }
    #   tool result:          { role: "tool", tool_call_id:, content: }
    #
    # This module converts that canonical format to Anthropic native on the way OUT,
    # and converts Anthropic native back to canonical on the way IN.
    module Anthropic
      module_function

      # Same "no explicit level" set the OpenAI adapter uses: the sessionbar and
      # config paths only ever emit these values or a concrete low..max level.
      OFF_EFFORT_VALUES = %w[off nothink disabled none].freeze

      # Normalise a /v1/messages usage block to the codebase's canonical
      # (OpenAI-style) prompt_tokens: total input including cache_read but
      # excluding cache_creation.
      #
      # Anthropic reports input_tokens as the post-breakpoint tail only, with
      # the cache buckets disjoint from it. Some /v1/messages-compatible
      # gateways instead report input_tokens as the FULL input with both cache
      # buckets already folded in; adding cache_read there would bill the whole
      # cached prefix twice. Detect that by whether the cache buckets already
      # fit inside input_tokens.
      def normalise_prompt_tokens(input_tokens, cache_read, cache_creation)
        cached_input = cache_read + cache_creation
        if cached_input.positive? && input_tokens >= cached_input
          input_tokens - cache_creation
        else
          input_tokens + cache_read
        end
      end

      # ── Message type identification ───────────────────────────────────────────

      # Returns true if the message is an Anthropic-native tool result stored in
      # @messages (role: "user" with content array containing tool_result blocks).
      # NOTE: After the refactor, new tool results are stored in canonical format
      # (role: "tool"). This helper handles legacy messages that might exist in
      # older sessions.
      def tool_result_message?(msg)
        msg[:role] == "user" &&
          msg[:content].is_a?(Array) &&
          msg[:content].any? { |b| b.is_a?(Hash) && b[:type] == "tool_result" }
      end

      # Returns the tool_use_ids referenced in an Anthropic-native tool result message.
      def tool_use_ids(msg)
        return [] unless tool_result_message?(msg)

        msg[:content].select { |b| b[:type] == "tool_result" }.map { |b| b[:tool_use_id] }
      end

      # Anthropic requires tool_use.id to match ^[a-zA-Z0-9_-]+$ (max 128 chars).
      # Some OpenAI-compatible upstreams (e.g. kimi-k2.6) return ids like "tool_name:0"
      # — fine for OpenAI, rejected by Anthropic. We replace illegal chars with "_"
      # at the format boundary so ids stay self-consistent across use/result pairs
      # (pure function → same input maps to same output in both directions).
      def sanitize_tool_use_id(id)
        s = id.to_s
        s = s.gsub(/[^a-zA-Z0-9_-]/, "_")
        s.length > 128 ? s[0, 128] : s
      end

      # ── Request building ──────────────────────────────────────────────────────

      # Convert canonical @messages + tools into an Anthropic API request body.
      # @param messages [Array<Hash>] canonical messages (may include system)
      # @param model    [String]
      # @param tools    [Array<Hash>] OpenAI-style tool definitions
      # @param max_tokens [Integer]
      # @param caching_enabled [Boolean]
      # @return [Hash] ready to serialize as JSON body
      def build_request_body(messages, model, tools, max_tokens, caching_enabled, reasoning_effort: nil)
        system_messages = messages.select { |m| m[:role] == "system" }
        regular_messages = messages.reject { |m| m[:role] == "system" }

        system_text = system_messages.map { |m| extract_text(m[:content]) }.join("\n\n")

        api_messages = regular_messages.map { |msg| to_api_message(msg, caching_enabled) }
        api_messages = merge_consecutive_tool_results(api_messages)
        api_tools    = tools&.map { |t| to_api_tool(t) }

        if caching_enabled && api_tools&.any?
          api_tools.last[:cache_control] = { type: "ephemeral" }
        end

        body = { model: model, max_tokens: max_tokens, messages: api_messages }
        body[:system] = system_text unless system_text.empty?
        body[:tools]  = api_tools   if api_tools&.any?

        # Kimi (Moonshot Coding Plan) models routed through the Anthropic
        # /v1/messages format expect thinking:{type:"enabled"} — the native
        # Anthropic "adaptive" type is Claude-specific and is silently ignored
        # by the Kimi backend, so thinking never actually activates on K3.
        #
        # K3 additionally supports a "max" effort level (strongest reasoning)
        # beyond the standard low/medium/high triple. The generic
        # normalized_effort() helper drops "max" because it only whitelists
        # the standard three levels, making K3's signature strongest-reasoning
        # mode unreachable through this format adapter.
        #
        # This branch only changes K3's wire format; every other model keeps
        # using the adaptive path below unchanged. When reasoning_effort is
        # nil/empty we leave the body untouched (provider default), and we
        # never emit output_config for "on" so the backend can pick its own
        # default — both behaviours match the official kimi CLI.
        #
        # Platform gateways prefix the upstream id (oc-/dsk-/abs-/or-); strip
        # the route tag so family rules see the real model name.
        name = Providers.upstream_model_name(model)
        if name.match?(/\A(kimi-)?k3/i)
          effort_str = reasoning_effort.to_s
          k3_effort =
            case effort_str
            when "max", "xhigh"              then "max"
            when "high", "medium", "low"     then effort_str
            else                                  nil
            end
          body[:thinking] = { type: "enabled" }
          body[:output_config] = { effort: k3_effort } if k3_effort
        elsif name.match?(/\Aminimax-(?:m4|m3[.]1-flash)\z/i)
          # Both models always think; use the lightest supported effort for "off".
          effort = if OFF_EFFORT_VALUES.include?(reasoning_effort.to_s)
                     "low"
                   else
                     normalized_effort(reasoning_effort)
                   end
          body[:output_config] = { effort: effort } if effort
        elsif name.match?(/\Aminimax-m3\z/i)
          # M3 defaults to disabled on this transport and ignores effort.
          effort_str = reasoning_effort.to_s
          if OFF_EFFORT_VALUES.include?(effort_str)
            body[:thinking] = { type: "disabled" }
          elsif !effort_str.empty?
            body[:thinking] = { type: "adaptive" }
          end
        elsif (effort = normalized_effort(reasoning_effort))
          body[:thinking] = { type: "adaptive" }
          body[:output_config] = { effort: effort }
        end

        body
      end

      private_class_method def self.normalized_effort(effort)
        return nil if effort.nil? || effort.to_s.empty?
        s = effort.to_s
        %w[low medium high xhigh max].include?(s) ? s : nil
      end

      # Merge consecutive tool_result user messages into a single user message.
      # Anthropic requires all tool_results for an assistant turn to appear in
      # a SINGLE user message immediately following the assistant. When an
      # assistant calls multiple tools, the canonical format produces one
      # role:"tool" message per result, which to_api_message converts into
      # separate role:"user" messages — breaking the Anthropic contract.
      private_class_method def self.merge_consecutive_tool_results(api_messages)
        result = []
        pending = nil

        api_messages.each do |msg|
          if msg[:role] == "user" && msg[:content].is_a?(Array) &&
             msg[:content].any? { |b| b.is_a?(Hash) && b[:type] == "tool_result" }
            if pending
              pending[:content] += msg[:content]
            else
              pending = msg
              result << pending
            end
          else
            pending = nil
            result << msg
          end
        end

        result
      end

      # ── Response parsing ──────────────────────────────────────────────────────

      # Parse Anthropic API response into canonical internal format.
      # @param data [Hash] parsed JSON response body
      # @return [Hash] canonical response: { content:, tool_calls:, finish_reason:, usage: }
      def parse_response(data)
        blocks  = data["content"] || []
        usage   = data["usage"]   || {}

        content = blocks.select { |b| b["type"] == "text" }.map { |b| b["text"] }.join("")

        # tool_calls use canonical format (id, function: {name, arguments})
        tool_calls = blocks.select { |b| b["type"] == "tool_use" }.map do |tc|
          args = tc["input"].is_a?(String) ? tc["input"] : tc["input"].to_json
          { id: tc["id"], type: "function", name: tc["name"], arguments: args }
        end

        # Map Anthropic stop_reason → OpenAI-style finish_reason so downstream
        # (llm_caller empty-response detector, agent loop, CostTracker) stays
        # provider-agnostic. Each cluster shares the same semantic class:
        #   stop     — natural end of turn (end_turn / pause_turn / stop_sequence)
        #   length   — token or context-window limit hit (max_tokens /
        #              model_context_window_exceeded; mapping the latter to
        #              "length" also prevents a futile retry in llm_caller's
        #              empty-response detector, which exempts "length")
        #   content_filter — model declined (refusal)
        #   other    — context compaction (compaction)
        # Note: `compaction` is a real stop_reason but only emitted under the
        # `compact-2026-01-12` beta header (server-side context compaction),
        # so it is not yet in the stable SDK's StopReason literal list.
        # See: https://platform.claude.com/docs/en/build-with-claude/compaction
        # Unmapped values fall through unchanged.
        finish_reason = case data["stop_reason"]
                        when "end_turn", "pause_turn", "stop_sequence" then "stop"
                        when "tool_use"   then "tool_calls"
                        when "max_tokens", "model_context_window_exceeded" then "length"
                        when "refusal"    then "content_filter"
                        when "compaction" then "other"
                        else data["stop_reason"]
                        end

        # Normalise to the codebase's canonical shape (OpenAI-style) so downstream
        # (ModelPricing.calculate_cost, CostTracker, show_token_usage) stays
        # provider-agnostic:
        #
        #   prompt_tokens     = total input incl. cache_read, excl. cache_write
        #                       (ModelPricing does
        #                        `regular_input = prompt_tokens - cache_read`.)
        #   completion_tokens = output
        #   total_tokens      = THIS TURN'S new compute volume
        #                     = non_cached + cache_creation + output
        #                       (cache_read is excluded because hits are ~free /
        #                        already-paid-for; cache_creation IS new work this
        #                        turn even though it's billed at write_rate.)
        #   cache_read_input_tokens / cache_creation_input_tokens → independent fields
        #
        # total_tokens is purely presentational. CostTracker treats it as the
        # per-iteration delta directly (no subtraction of previous_total), which
        # is the correct reading when total_tokens already means "new work this
        # turn" rather than "cumulative".
        raw_input_tokens  = usage["input_tokens"].to_i
        cache_read        = usage["cache_read_input_tokens"].to_i
        cache_creation    = usage["cache_creation_input_tokens"].to_i
        output_tokens     = usage["output_tokens"].to_i

        prompt_tokens = normalise_prompt_tokens(raw_input_tokens, cache_read, cache_creation)

        usage_data = {
          prompt_tokens:      prompt_tokens,
          completion_tokens:  output_tokens,
          # Per-turn new compute: what the server freshly processed this request.
          # Excludes cache_read (nearly free, already-paid-for). Derived from the
          # normalised prompt_tokens so it stays correct under both conventions.
          total_tokens:       (prompt_tokens - cache_read) + cache_creation + output_tokens,
          # Signal to CostTracker: total_tokens above is already the per-turn
          # delta (not a running cumulative like OpenAI's). CostTracker should
          # NOT subtract previous_total when this flag is truthy.
          # OpenAI parse leaves this field unset; Bedrock may adopt the same
          # convention in future if we normalise it there too.
          total_is_per_turn: true
        }
        usage_data[:cache_read_input_tokens]     = cache_read     if cache_read     > 0
        usage_data[:cache_creation_input_tokens] = cache_creation if cache_creation > 0

        { content: content, tool_calls: tool_calls, finish_reason: finish_reason,
          usage: usage_data, raw_api_usage: usage }
      end

      # ── Tool result formatting ────────────────────────────────────────────────
      # Format tool results into canonical messages to append to @messages.
      # Input:  response (canonical, has :tool_calls), tool_results array
      # Output: canonical messages: [{ role: "tool", tool_call_id:, content: }]
      def format_tool_results(response, tool_results)
        results_map = tool_results.each_with_object({}) { |r, h| h[r[:id]] = r }

        response[:tool_calls].map do |tc|
          result = results_map[tc[:id]]
          {
            role: "tool",
            tool_call_id: tc[:id],
            content: result ? result[:content] : { error: "Tool result missing" }.to_json
          }
        end
      end

      # ── Private helpers ───────────────────────────────────────────────────────

      # Convert a single canonical message to Anthropic API format.
      # caching_enabled is kept for signature compatibility but is no longer used here —
      # cache_control markers are embedded into messages by Client#apply_message_caching
      # before build_request_body is called.
      private_class_method def self.to_api_message(msg, _caching_enabled)
        return { role: "assistant", content: msg[:minimax_tool_turn][:items] } if msg[:minimax_tool_turn]

        role      = msg[:role]
        content   = msg[:content]
        tool_calls = msg[:tool_calls]

        # assistant with tool_calls → content blocks with tool_use
        if role == "assistant" && tool_calls&.any?
          blocks = []
          blocks << { type: "text", text: content } if content.is_a?(String) && !content.empty?
          blocks.concat(content_to_blocks(content)) if content.is_a?(Array)

          tool_calls.each do |tc|
            func  = tc[:function] || tc
            name  = func[:name]  || tc[:name]
            raw_args = func[:arguments] || tc[:arguments]
            input =
              if raw_args.is_a?(String)
                begin
                  JSON.parse(raw_args)
                rescue JSON::ParserError => e
                  Clacky::Logger.warn("message_format.anthropic.tool_args_parse_failed",
                    tool_name: name.to_s,
                    tool_call_id: tc[:id].to_s,
                    args_len: raw_args.length,
                    args_head: raw_args[0, 120],
                    error: e.message
                  ) if defined?(Clacky::Logger)
                  {}
                end
              else
                raw_args
              end
            blocks << { type: "tool_use", id: sanitize_tool_use_id(tc[:id]), name: name, input: input || {} }
          end

          return { role: "assistant", content: blocks }
        end

        # canonical tool result (role: "tool") → Anthropic user message with tool_result block
        if role == "tool"
          # Strip any cache_control that Client#apply_message_caching may have
          # embedded INSIDE msg[:content] (it wraps string content as
          # [{type:"text", text:..., cache_control:{...}}]). We hoist that
          # marker up to the tool_result block itself below — that's where
          # Anthropic expects the marker for a tool_result turn.
          #
          # CRITICAL: if we leave cache_control on the inner text block, the
          # tool_result.content shape flips between "string" and
          # "[{text,cache_control}]" depending on whether this message is the
          # current cache breakpoint — which mutates the cached prefix every
          # turn and destroys cache_read hit-rate (the classic "cache_read
          # stuck at tiny number" symptom).
          hoisted_cache_control = nil
          raw_content = msg[:content]
          if raw_content.is_a?(Array) &&
             raw_content.length == 1 &&
             raw_content.first.is_a?(Hash) &&
             raw_content.first[:type] == "text" &&
             raw_content.first[:cache_control]
            hoisted_cache_control = raw_content.first[:cache_control]
            raw_content = raw_content.first[:text]
          end

          # If content is an Array of canonical blocks (e.g. image_url + text from file_reader),
          # convert each block to Anthropic format via content_to_blocks.
          # Plain strings pass through unchanged.
          tool_content = if raw_content.is_a?(Array)
                           content_to_blocks(raw_content)
                         else
                           raw_content
                         end
          block = { type: "tool_result", tool_use_id: sanitize_tool_use_id(msg[:tool_call_id]), content: tool_content }
          block[:cache_control] = hoisted_cache_control if hoisted_cache_control
          return { role: "user", content: [block] }
        end

        # legacy Anthropic-native tool result already in user+tool_result format — pass through
        if role == "user" && content.is_a?(Array) && content.any? { |b| b.is_a?(Hash) && b[:type] == "tool_result" }
          return { role: "user", content: content }
        end

        # regular user/assistant message
        # NOTE: cache_control markers are applied by Client#apply_message_caching before
        # build_request_body is called. We must NOT add extra cache_control here, because:
        #   1. apply_message_caching already placed the marker on the correct breakpoint message.
        #   2. Adding cache_control to every user message causes Anthropic to treat every
        #      user message as a cache breakpoint, which invalidates the intended cache boundary
        #      and results in cache misses (cache_read=0) every turn.
        blocks = content_to_blocks(content)
        # Anthropic rejects messages with an empty content array — use a placeholder text block.
        blocks = [{ type: "text", text: "..." }] if blocks.empty?
        { role: role, content: blocks }
      end

      # Convert content (String or Array) to Anthropic content block array.
      # cache_control markers already embedded by Client#apply_message_caching are preserved.
      private_class_method def self.content_to_blocks(content)
        case content
        when String
          # Anthropic rejects blank text blocks — skip empty strings
          return [] if content.empty?

          [{ type: "text", text: content }]
        when Array
          content.map { |b| normalize_block(b) }.compact
        else
          str = content.to_s
          return [] if str.empty?

          [{ type: "text", text: str }]
        end
      end

      # Normalize a single content block to Anthropic format.
      private_class_method def self.normalize_block(block)
        return block unless block.is_a?(Hash)

        case block[:type]
        when "text"
          # Anthropic rejects blank text blocks — drop them instead of sending { type:"text", text:"" }
          text = block[:text]
          return nil if text.nil? || text.empty?

          # Preserve cache_control if present (placed by Client#apply_message_caching)
          result = { type: "text", text: text }
          result[:cache_control] = block[:cache_control] if block[:cache_control]
          result
        when "image_url"
          url = block.dig(:image_url, :url) || block[:url]
          url_to_image_block(url)
        when "image"
          block  # already Anthropic format
        when "tool_result", "tool_use"
          block  # pass through
        else
          block
        end
      end

      # Convert an image URL to Anthropic image block.
      private_class_method def self.url_to_image_block(url)
        return nil unless url

        if url.start_with?("data:")
          match = url.match(/^data:([^;]+);base64,(.*)$/)
          if match
            { type: "image", source: { type: "base64", media_type: match[1], data: match[2] } }
          else
            { type: "image", source: { type: "url", url: url } }
          end
        else
          { type: "image", source: { type: "url", url: url } }
        end
      end

      # Convert OpenAI-style tool definition to Anthropic format.
      private_class_method def self.to_api_tool(tool)
        func = tool[:function] || tool
        { name: func[:name], description: func[:description], input_schema: func[:parameters] }
      end

      # Extract plain text from content (String or Array).
      private_class_method def self.extract_text(content)
        case content
        when String then content
        when Array  then content.map { |b| b.is_a?(Hash) ? (b[:text] || "") : b.to_s }.join("\n")
        else             content.to_s
        end
      end
    end
  end
end
