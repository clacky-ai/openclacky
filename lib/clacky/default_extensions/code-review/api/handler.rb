# frozen_string_literal: true

require "json"
require "securerandom"
require "time"
require "clacky/oauth/device_flow"
require_relative "store"
require_relative "github"

# Backend of the built-in "代码审查" extension: GitHub device-flow login plus
# pull request listing, detail, diff, approval and comment endpoints. The class lives at
# top level because the extension loader wraps handler files in an anonymous
# module on reload — a `module Clacky` wrapper would resolve `Clacky` to that
# wrapper's own constant and fail.
class CodeReviewExtension < Clacky::ApiExtension
  GITHUB_AUTH_HOST = "https://github.com"
    DEVICE_AUTHORIZATION_PATH = "/login/device/code"
    TOKEN_PATH = "/login/oauth/access_token"
    DEFAULT_SCOPE = "read:user"
    SECTIONS = %w[recent created review_requested team_review_requested merged].freeze
    MERGE_METHODS = %w[merge squash rebase].freeze
    PRS_CACHE_TTL = 60
    TEAMS_CACHE_TTL = 600
    DEFAULT_LIMIT = 30
    MAX_LIMIT = 50
    FLOW_TTL = 900
    MAX_PROMPT_LENGTH = 4000
    REVIEW_POLL_INTERVAL = 2
    REVIEW_TIMEOUT = 45 * 60

    timeout 30

    class << self
      attr_accessor :store_dir, :github_requester

      def flows
        @flows ||= {}
      end

      def flows_mutex
        @flows_mutex ||= Mutex.new
      end

      def cache
        @cache ||= {}
      end

      def cache_mutex
        @cache_mutex ||= Mutex.new
      end

      def reset_state!
        flows_mutex.synchronize { flows.clear }
        cache_mutex.synchronize { cache.clear }
      end

      def read_cache(key, ttl)
        cache_mutex.synchronize do
          entry = cache[key]
          return nil if entry.nil? || entry[:expires_at] < Time.now.to_i
          entry[:value]
        end
      end

      def write_cache(key, value, ttl)
        cache_mutex.synchronize do
          cache[key] = { value: value, expires_at: Time.now.to_i + ttl }
        end
        value
      end

      def last_assistant_text(messages)
        Array(messages).reverse.each do |msg|
          next unless msg.is_a?(Hash)
          role = msg.key?(:role) ? msg[:role] : msg["role"]
          next unless role.to_s == "assistant"
          content = msg.key?(:content) ? msg[:content] : msg["content"]
          text = message_text(content)
          return text unless text.strip.empty?
        end
        ""
      end

      def message_text(content)
        case content
        when String then content
        when Array
          content.map { |block| block.is_a?(Hash) ? (block[:text] || block["text"]).to_s : block.to_s }.join
        when nil then ""
        else content.to_s
        end
      end

      def extract_review_summary(agent)
        return "" unless agent.respond_to?(:history)
        last_assistant_text(agent.history.to_a)
      end

      def finalize_review(store, key, session_id, summary:, failed:, error: nil)
        store.update_review(key) do |record|
          next record unless record["session_id"].to_s == session_id && record["status"] == "running"
          merged = record.merge(
            "status" => failed ? "failed" : "done",
            "summary" => summary.to_s,
            "finished_at" => Time.now.utc.iso8601
          )
          merged["error"] = error.to_s unless error.to_s.empty?
          merged
        end
      end

      # Follows one review session off the request path and writes its final
      # reply into the review record once the agent stops running. A session
      # evicted from the registry still leaves us the agent reference captured
      # while polling, so the summary survives the eviction.
      def watch_review(session_id:, key:, store_dir:, registry:)
        Clacky::ThreadRegistry.spawn(name: "code-review-watch:#{session_id}", daemon: true) do
          deadline = Time.now + REVIEW_TIMEOUT
          agent = nil
          status = nil
          error = nil

          loop do
            live = registry&.get(session_id)
            if live.nil?
              status = :gone
              break
            end

            agent = live[:agent] if live[:agent]
            state = live[:status]
            if state == :running
              if Time.now > deadline
                status = :timeout
                break
              end
              sleep REVIEW_POLL_INTERVAL
              next
            end

            status = state
            error = live[:error]
            break
          end

          summary = extract_review_summary(agent)
          failed = status == :error || status == :timeout || summary.strip.empty?
          fail_reason = if status == :timeout
                          "timeout"
                        elsif status == :error
                          error.to_s
                        else
                          summary.strip.empty? ? "empty" : nil
                        end
          store = Clacky::CodeReview::Store.new(dir: store_dir)
          finalize_review(store, key, session_id, summary: summary, failed: failed, error: fail_reason)
        end
      end
    end

    get "/status" do
      store = build_store
      token = store.github_token
      json(
        configured: !store.github_client_id.empty?,
        connected: !token.nil?,
        provider: "github",
        account: token && token["account"].is_a?(Hash) ? token["account"] : nil,
        review_prompt: store.settings["review_prompt"].to_s
      )
    end

    post "/auth/start" do
      store = build_store
      client_id = store.github_client_id
      error!("GitHub Client ID is not configured", status: 422, error_type: "not_configured") if client_id.empty?

      start = begin
        device_flow(client_id, store).start
      rescue Clacky::OAuth::DeviceFlow::Error => e
        error!("Failed to start GitHub authorization: #{e.message}", status: 502, error_type: "network")
      end

      now = Time.now.to_i
      flow_id = SecureRandom.hex(9)
      interval = [start.interval.to_i, 1].max
      expires_in = start.expires_in.to_i > 0 ? start.expires_in.to_i : FLOW_TTL
      self.class.flows_mutex.synchronize do
        self.class.flows.delete_if { |_id, entry| entry[:expires_at] < now }
        self.class.flows[flow_id] = {
          device_code: start.device_code.to_s,
          interval: interval,
          expires_at: now + expires_in,
          next_poll_at: 0
        }
      end

      json(
        flow_id: flow_id,
        user_code: start.user_code.to_s,
        verification_uri: start.verification_uri.to_s,
        verification_uri_complete: start.verification_uri_complete.to_s,
        expires_in: expires_in,
        interval: interval
      )
    end

    post "/auth/poll" do
      flow_id = json_body["flow_id"].to_s
      entry = self.class.flows_mutex.synchronize { self.class.flows[flow_id] }
      error!("Authorization flow not found or expired", status: 404, error_type: "flow_not_found") if entry.nil?

      now = Time.now.to_i
      if entry[:expires_at] < now
        self.class.flows_mutex.synchronize { self.class.flows.delete(flow_id) }
        next json(status: "expired")
      end
      next json(status: "pending") if entry[:next_poll_at] > now

      store = build_store
      result = begin
        device_flow(store.github_client_id, store).poll(entry[:device_code])
      rescue Clacky::OAuth::DeviceFlow::Error => e
        error!("GitHub token polling failed: #{e.message}", status: 502, error_type: "network")
      end

      case result.status
      when :success
        token = result.token["access_token"].to_s
        account = begin
          build_github(token).viewer
        rescue Clacky::CodeReview::GitHub::Error
          { "login" => "", "name" => "", "avatar_url" => "" }
        end
        store.save_github_token(
          "access_token" => token,
          "token_type" => result.token["token_type"].to_s,
          "scope" => result.token["scope"].to_s,
          "account" => account,
          "connected_at" => Time.now.utc.iso8601
        )
        self.class.flows_mutex.synchronize { self.class.flows.delete(flow_id) }
        json(status: "success", account: account)
      when :expired
        self.class.flows_mutex.synchronize { self.class.flows.delete(flow_id) }
        json(status: "expired")
      when :error
        self.class.flows_mutex.synchronize { self.class.flows.delete(flow_id) }
        json(status: "error", error: result.error.to_s, message: result.error_description.to_s)
      else
        handle_pending_poll(flow_id, entry, result, now)
      end
    end

    post "/logout" do
      build_store.clear_github_token
      json(ok: true)
    end

    get "/prs" do
      section = query["section"].to_s
      section = "recent" unless SECTIONS.include?(section)
      limit = (query["limit"] || DEFAULT_LIMIT).to_i
      limit = DEFAULT_LIMIT if limit <= 0
      limit = MAX_LIMIT if limit > MAX_LIMIT
      refresh = query["refresh"].to_s == "1"

      with_github do |client, store, token|
        login = token.dig("account", "login").to_s
        cache_key = "prs:#{login}:#{section}:#{limit}"
        items = refresh ? nil : self.class.read_cache(cache_key, PRS_CACHE_TTL)
        if items.nil?
          items = client.search_pull_requests(section, limit: limit)
          self.class.write_cache(cache_key, items, PRS_CACHE_TTL)
        end
        reviews = store.reviews
        annotated = items.map do |item|
          record = reviews["#{item['repo']}##{item['number']}"]
          record.is_a?(Hash) ? item.merge("review" => record["status"]) : item
        end
        json(section: section, items: annotated)
      end
    end

    get "/reviews" do
      store = build_store
      resolved = {}
      store.reviews.each do |key, record|
        next unless record.is_a?(Hash)
        current = record["status"] == "running" ? current_review(store, key) : record
        resolved[key] = current if current
      end
      json(reviews: resolved)
    end

    get "/prs/:owner/:repo/:number" do
      with_github do |client, store, _token|
        detail = client.pull_request_detail(params[:owner], params[:repo], params[:number])
        commits = begin
          client.pull_commits(params[:owner], params[:repo], params[:number])
        rescue Clacky::CodeReview::GitHub::Error
          []
        end
        key = review_key(params[:owner], params[:repo], params[:number])
        json(pull_request: detail, commits: commits, review: current_review(store, key))
      end
    end

    get "/prs/:owner/:repo/:number/reviews" do
      store = build_store
      key = review_key(params[:owner], params[:repo], params[:number])
      json(review: current_review(store, key))
    end

    post "/prs/:owner/:repo/:number/reviews" do
      prompt = json_body["prompt"].to_s.strip
      error!("Review prompt cannot be empty", status: 422, error_type: "invalid") if prompt.empty?
      error!("Review prompt is too long", status: 422, error_type: "invalid") if prompt.length > MAX_PROMPT_LENGTH

      owner = params[:owner].to_s
      repo = params[:repo].to_s
      number = params[:number].to_s
      key = review_key(owner, repo, number)
      store = build_store

      existing = current_review(store, key)
      if existing.is_a?(Hash) && existing["status"] == "running"
        json(review: existing)
      else
        name = json_body["name"].to_s.strip
        name = "Review #{owner}/#{repo}##{number}" if name.empty?

        session_id = create_session(name: name, prompt: prompt, source: "ext")
        record = {
          "session_id" => session_id,
          "status" => "running",
          "started_at" => Time.now.utc.iso8601
        }
        store.save_review(key, record)
        self.class.watch_review(
          session_id: session_id,
          key: key,
          store_dir: self.class.store_dir,
          registry: registry
        )
        json(review: record)
      end
    end

    get "/prs/:owner/:repo/:number/files" do
      with_github do |client, _store, _token|
        files = client.pull_files(params[:owner], params[:repo], params[:number])
        json(files: files)
      end
    end

    get "/settings" do
      json(review_prompt: build_store.settings["review_prompt"].to_s)
    end

    post "/settings" do
      prompt = json_body["review_prompt"].to_s.strip
      error!("Prompt is too long", status: 422, error_type: "invalid") if prompt.length > MAX_PROMPT_LENGTH
      store = build_store
      prompt.empty? ? store.update_settings("review_prompt" => nil) : store.update_settings("review_prompt" => prompt)
      json(review_prompt: prompt)
    end

    get "/prs/:owner/:repo/:number/access" do
      with_github do |client, _store, _token|
        json(can_write: client.app_installed?(params[:owner], params[:repo]))
      end
    end

    post "/prs/:owner/:repo/:number/approve" do
      with_github do |client, _store, _token|
        client.approve_pull_request(params[:owner], params[:repo], params[:number])
        json(ok: true)
      end
    end

    post "/prs/:owner/:repo/:number/merge" do
      method = json_body["merge_method"].to_s.strip
      unless method.empty? || MERGE_METHODS.include?(method)
        error!("Unsupported merge_method", status: 422, error_type: "invalid")
      end
      with_github do |client, _store, _token|
        client.merge_pull_request(params[:owner], params[:repo], params[:number], method.empty? ? nil : method)
        json(ok: true)
      end
    end

    post "/prs/:owner/:repo/:number/comments" do
      body = json_body["body"].to_s.strip
      error!("Comment cannot be empty", status: 422, error_type: "invalid") if body.empty?
      with_github do |client, _store, _token|
        client.comment_pull_request(params[:owner], params[:repo], params[:number], body)
        json(ok: true)
      end
    end

    private def review_key(owner, repo, number)
      "#{owner}/#{repo}##{number}"
    end

    # Returns the stored review record, finishing a stale "running" one from
    # whatever truth is left: the live registry, or the session on disk after
    # a restart / eviction.
    private def current_review(store, key)
      record = store.review(key)
      return record unless record.is_a?(Hash) && record["status"] == "running"

      session_id = record["session_id"].to_s
      live = registry&.get(session_id)
      if live
        return record if live[:status] == :running
        summary = self.class.extract_review_summary(live[:agent])
        failed = live[:status] == :error || summary.strip.empty?
        return self.class.finalize_review(store, key, session_id,
                                          summary: summary, failed: failed,
                                          error: live[:status] == :error ? live[:error] : nil)
      end

      data = session_manager&.load(session_id)
      unless data
        return self.class.finalize_review(store, key, session_id,
                                          summary: "", failed: true, error: "session_ended")
      end

      summary = self.class.last_assistant_text(data[:messages])
      stats = data[:stats].is_a?(Hash) ? data[:stats] : {}
      success = stats[:last_status].to_s == "success" && !summary.strip.empty?
      self.class.finalize_review(store, key, session_id,
                                 summary: summary, failed: !success,
                                 error: success ? nil : "session_ended")
    end

    private def handle_pending_poll(flow_id, entry, result, now)
      case result.error.to_s
      when "access_denied"
        self.class.flows_mutex.synchronize { self.class.flows.delete(flow_id) }
        json(status: "denied")
      else
        slow_down = result.error.to_s == "slow_down"
        interval = entry[:interval].to_i + (slow_down ? 5 : 0)
        self.class.flows_mutex.synchronize do
          entry[:interval] = interval
          entry[:next_poll_at] = now + interval
        end
        json(status: "pending", slow_down: slow_down, interval: interval)
      end
    end

    private def build_store
      Clacky::CodeReview::Store.new(dir: self.class.store_dir)
    end

    private def build_github(token)
      Clacky::CodeReview::GitHub.new(token: token, requester: self.class.github_requester)
    end

    private def device_flow(client_id, store)
      config = {
        "flow" => "device_code",
        "client_id" => client_id,
        "auth_host" => GITHUB_AUTH_HOST,
        "device_authorization_path" => DEVICE_AUTHORIZATION_PATH,
        "token_path" => TOKEN_PATH,
        "poll_code_field" => "device_code"
      }
      scope = store.settings["github_scope"].to_s.strip
      config["scope"] = scope.empty? ? DEFAULT_SCOPE : scope
      # Stay well under the route's 30s timeout so a stalled GitHub call
      # answers 502 instead of being killed mid-request.
      Clacky::OAuth::DeviceFlow.new(config: config, requester: method(:oauth_request))
    end

    private def oauth_request(method, url, headers, body)
      Clacky::OAuth::Http.request(method, url, headers, body, open_timeout: 5, read_timeout: 8)
    end

    private def with_github
      store = build_store
      token = store.github_token
      error!("Not connected to GitHub", status: 401, error_type: "not_connected") if token.nil?

      client = build_github(token["access_token"])
      begin
        yield client, store, token
      rescue Clacky::CodeReview::GitHub::Error => e
        status = case e.error_type
                 when "unauthorized" then 401
                 when "not_found" then 404
                 when "rate_limited" then 429
                 when "app_not_installed" then 403
                 when "not_mergeable" then 405
                 else 502
                 end
        error_type = e.error_type || "github_error"
        error!(e.message, status: status, error_type: error_type)
      end
    end
  end
