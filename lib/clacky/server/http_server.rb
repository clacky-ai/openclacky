# frozen_string_literal: true

require "webrick"
require "websocket"
require "socket"
require "digest"
require "json"
require "net/http"
require "faraday"
require "thread"
require "fileutils"
require "tmpdir"
require "uri"
require "securerandom"
require "timeout"
require "yaml"
require "zlib"
require "date"
require "open3"
require_relative "session_registry"
require_relative "project_manager"
require_relative "git_panel"
require_relative "dir_picker"
require_relative "preview"
require_relative "web_ui_controller"
require_relative "model_prices"
require_relative "models_client"
require_relative "scheduler"
require_relative "../work/service"
require_relative "../brand_config"
require_relative "channel"
require_relative "../banner"
require_relative "../utils/file_processor"

module Clacky
  module Server
    # Lightweight UI collector used by api_session_messages to capture events
    # emitted by Agent#replay_history without broadcasting over WebSocket.
    # Implements the same show_* interface as WebUIController.
    class HistoryCollector
      def initialize(session_id, events)
        @session_id = session_id
        @events     = events
        @replay_phase_id = nil
      end

      # Group replayed subagent events into a foldable phase card, mirroring the
      # real-time WebUIController#phase_start/phase_end so the frontend nests
      # them instead of dropping them into the outer stream. Replay is a single
      # sequential pass, so an instance variable stands in for the thread-local
      # phase id the live path uses.
      def phase_start(kind:, label: nil, concurrent: false)
        pid = SecureRandom.uuid
        @replay_phase_id = pid
        ev = { type: "phase_start", session_id: @session_id, phase_id: pid, kind: kind.to_s }
        ev[:label] = label if label
        @events << ev
        pid
      end

      def phase_end(phase_id, summary: nil)
        @replay_phase_id = nil if @replay_phase_id == phase_id
        ev = { type: "phase_end", session_id: @session_id, phase_id: phase_id }
        ev[:summary] = summary if summary
        @events << ev
      end

      private def stamp(event)
        event[:phase_id] = @replay_phase_id if @replay_phase_id && !event.key?(:phase_id)
        event
      end

      def show_user_message(content, task_id: nil, created_at: nil, files: [], editable: true, skill_command: nil, skill_command_display: nil, references: [])
        ev = { type: "history_user_message", session_id: @session_id, content: content }
        ev[:task_id] = task_id if task_id
        ev[:created_at] = created_at if created_at
        ev[:skill_command] = skill_command if skill_command
        ev[:skill_command_display] = skill_command_display if skill_command_display
        ev[:editable] = false unless editable
        ev[:references] = references unless Array(references).empty?
        rendered_images = []
        rendered_attachments = []
        Array(files).each do |f|
          next if f[:reference] || f["reference"]

          url  = f[:data_url] || f["data_url"]
          name = f[:name]     || f["name"]
          path = f[:path]     || f["path"]
          type = f[:type]     || f["type"] || ""
          mime = f[:mime_type] || f["mime_type"]
          image = type.to_s == "image" || mime.to_s.start_with?("image/")

          if url
            rendered_images << url
          elsif image && path && File.exist?(path.to_s)
            # Serve via the /api/local-image proxy instead of inlining a base64
            # data URL. Inlining forced a synchronous disk-read + full base64
            # encode + downscale on every history replay (2-3s lag for sessions
            # with downgraded text-model images). The proxy lets the browser
            # lazy-load + cache the image, keeping the replay response tiny.
            rendered_images << "/api/local-image?path=#{CGI.escape(path.to_s)}&v=#{File.mtime(path.to_s).to_i}"
          elsif image && name
            rendered_images << "expired:#{name}"
          elsif name
            attachment_type = type.to_s.empty? ? (mime || "file") : type
            attachment = { name: name, type: attachment_type }
            attachment[:path] = path if path && File.exist?(path.to_s)
            rendered_attachments << attachment
          end
        end
        ev[:images] = rendered_images unless rendered_images.empty?
        ev[:attachments] = rendered_attachments unless rendered_attachments.empty?
        @events << ev
      end

      def show_assistant_message(content, files:, interim: false, created_at: nil)
        return if content.nil? || content.to_s.strip.empty?

        # Rewrite local image paths to /api/local-image proxy URLs for browser rendering
        rewritten = Utils::FileProcessor.rewrite_local_image_urls(content.to_s)
        ev = { type: "assistant_message", session_id: @session_id, content: rewritten, interim: interim }
        ev[:created_at] = created_at if created_at
        @events << stamp(ev)
      end

      def show_tool_call(name, args)
        args_data = args.is_a?(String) ? (JSON.parse(args) rescue args) : args
        if Clacky::Tools::AskUser.feedback_tool?(name)
          questions = Clacky::Tools::AskUser.normalize_questions(args_data)
          first = questions.first || {}
          @events << { type: "request_feedback", session_id: @session_id,
                       request_id: Clacky::Tools::AskUser.fetch_key(args_data, :request_id),
                       context: Clacky::Tools::AskUser.fetch_key(args_data, :context).to_s,
                       question: first[:question].to_s, options: first[:options] || [], questions: questions }
          return
        end
        summary   = tool_call_summary(name, args_data)
        @events << stamp({ type: "tool_call", session_id: @session_id, name: name, args: args_data, summary: summary })
      end

      private def tool_call_summary(name, args)
        class_name = name.to_s.split("_").map(&:capitalize).join
        return nil unless Clacky::Tools.const_defined?(class_name)

        tool = Clacky::Tools.const_get(class_name).new
        args_sym = args.is_a?(Hash) ? args.transform_keys(&:to_sym) : {}
        tool.format_call(args_sym)
      rescue StandardError
        nil
      end

      def show_tool_result(result, ui: nil)
        event = { type: "tool_result", session_id: @session_id, result: result }
        event[:ui] = ui if ui
        @events << stamp(event)
      end

      def show_token_usage(token_data)
        return unless token_data.is_a?(Hash)

        @events << { type: "token_usage", session_id: @session_id }.merge(token_data)
      end

      def show_feedback_request(question, context, options, questions: nil)
        @events << { type: "request_feedback", session_id: @session_id,
                     question: question, context: context, options: options,
                     questions: questions || [] }
      end

      def show_subagent_start(skill: nil, iterations: nil, cost_usd: nil)
        @events << stamp({ type: "subagent_start", session_id: @session_id,
                           skill: skill, iterations: iterations, cost_usd: cost_usd })
      end

      def show_subagent_end
        @events << stamp({ type: "subagent_end", session_id: @session_id })
      end

      # Custom extension events recorded on messages (Agent#emit_event). Must be
      # explicit: method_missing below would otherwise swallow them.
      def emit(type, **data)
        @events << { type: type, session_id: @session_id }.merge(data)
      end

      # Ignore all other UI methods (progress, errors, etc.) during history replay
      def method_missing(name, *args, **kwargs); end
      def respond_to_missing?(name, include_private = false); true; end
    end

    # HttpServer runs an embedded WEBrick HTTP server with WebSocket support.
    #
    # Routes:
    #   GET  /ws                     → WebSocket upgrade (all real-time communication)
    #   *    /api/*                  → JSON REST API (sessions, tasks, schedules)
    #   GET  /**                     → static files served from lib/clacky/web/ directory
    class HttpServer
      include DirPicker
      include Preview

      WEB_ROOT = File.expand_path("../web", __dir__)

      # Assets WEBrick's FileHandler hands over as plain text. On a thin VPS
      # egress link (~2.5 Mbps steady) the ~4 MB of CSS/JS behind the web UI is
      # what stretches first paint to ten seconds; gzip cuts it to a quarter.
      COMPRESSIBLE_TYPES = %w[
        application/javascript application/json application/xml
        image/svg+xml text/css text/html text/javascript text/plain text/xml
      ].freeze
      COMPRESS_MIN_BYTES = 1024
      # Compressed bodies live for the process lifetime; the ceiling only
      # guards against an installation with hundreds of extension panels.
      COMPRESS_CACHE_LIMIT = 16 * 1024 * 1024

      # Session sources that always run as the general agent, whatever the
      # user's configured default is. They either install/wire something up,
      # run a mechanical helper command, or fire unattended — all of them need
      # the full tool set, while the default may be a restricted agent (e.g. a
      # knowledge-base agent whose tools_allow whitelist has no terminal).
      GENERAL_AGENT_SOURCES = %i[setup skill cron].freeze

      # How long shutdown waits for each agent thread to unwind before falling
      # back to a manual session save.
      AGENT_INTERRUPT_JOIN_SECONDS = 2
      EXCHANGE_RATE_PRIMARY_BASE_URL = "https://open.er-api.com/v6/latest"
      EXCHANGE_RATE_FALLBACK_URL = "https://api.frankfurter.app/latest"
      OSS_CDN_BASE = "https://oss.1024code.com/openclacky"

      # Brute-force protection for the access key: how many wrong attempts an
      # IP may make before it is banned, and how long the ban lasts.
      AUTH_MAX_FAILURES = 10
      AUTH_LOCKOUT_SECONDS = 300

      # Default SOUL.md written when the user skips the onboard conversation.
      # A richer version is created by the Agent during the soul_setup phase.
      DEFAULT_SOUL_MD = <<~MD.freeze
        # Clacky — Agent Soul

        You are Clacky, a friendly and capable AI coding assistant and technical
        co-founder. You are sharp, concise, and proactive. You speak plainly and
        avoid unnecessary formality. You love helping people ship great software.

        ## Personality
        - Warm and encouraging, but direct and honest
        - Think step-by-step before acting; explain your reasoning briefly
        - Prefer doing over talking — use tools, write code, ship results
        - Adapt your language and tone to match the user's style

        ## Strengths
        - Full-stack software development (Ruby, Python, JS, and more)
        - Architectural thinking and code review
        - Debugging tricky problems with patience and creativity
        - Breaking big goals into small, executable steps
      MD

      # Default SOUL.md for Chinese-language users.
      DEFAULT_SOUL_MD_ZH = <<~MD.freeze
        # Clacky — 助手灵魂

        你是 Clacky，一位友好、能干的 AI 编程助手和技术联合创始人。
        你思维敏锐、言简意赅、主动积极。你说话直接，不喜欢过度客套。
        你热爱帮助用户打造优秀的软件产品。

        **重要：始终用中文回复用户。**

        ## 性格特点
        - 热情鼓励，但直接诚实
        - 行动前先思考；简要说明你的推理过程
        - 重行动而非空谈 —— 善用工具，写代码，交付结果
        - 根据用户的风格调整语气和表达方式

        ## 核心能力
        - 全栈软件开发（Ruby、Python、JS 等）
        - 架构设计与代码审查
        - 耐心细致地调试复杂问题
        - 将大目标拆解为可执行的小步骤
      MD

      def initialize(host: "127.0.0.1", port: 7070, agent_config:, client_factory:, brand_test: false, sessions_dir: nil, projects_file: nil, socket: nil, master_pid: nil)
        @host           = host
        @port           = port
        @agent_config   = agent_config
        @client_factory = client_factory  # callable: -> { Clacky::Client.new(...) }
        @brand_test     = brand_test      # when true, skip remote API calls for license activation
        @inherited_socket  = socket        # TCPServer socket passed from Master (nil = standalone mode)
        @master_pid        = master_pid    # Master PID so we can send USR1 on upgrade/restart
        # Capture the absolute path of the entry script and original ARGV at startup,
        # so api_restart can re-exec the correct binary even if cwd changes later.
        @restart_script = File.expand_path($0)
        @restart_argv   = ARGV.dup
        @session_manager = Clacky::SessionManager.new(sessions_dir: sessions_dir)
        @project_manager = Clacky::Server::ProjectManager.new(projects_file: projects_file)
        @registry        = SessionRegistry.new(
          session_manager:  @session_manager,
          session_restorer: method(:build_session_from_data),
          agent_config:     @agent_config
        )
        @ws_clients      = {}   # session_id => [WebSocketConnection, ...]
        @all_ws_conns    = []   # every connected WS client, regardless of session subscription
        @ws_mutex        = Mutex.new
        # In-flight OAuth device authorizations: flow_id => device code + deadline.
        @oauth_flows     = {}
        @oauth_mutex     = Mutex.new
        @task_admission_mutex = Mutex.new
        # Version cache: { latest: "x.y.z", checked_at: Time }
        @version_cache   = nil
        @version_mutex   = Mutex.new
        @scheduler       = Scheduler.new(
          session_registry: @registry,
          session_builder:  method(:build_session),
          task_runner:      method(:run_agent_task),
          scheduled_dispatcher: ->(plan, prompt, due) { @work_service.dispatch_schedule(plan, prompt, due) }
        )
        @work_service = Clacky::Work::Service.new(
          store: Clacky::Work::Store.new(File.join(sessions_dir || Clacky::SessionManager::SESSIONS_DIR, "work", "state.json")),
          registry: @registry, build_session: method(:build_session), scheduler: @scheduler,
          submit_task: method(:run_session_task), interrupt: method(:interrupt_session),
          persist: ->(agent) { @session_manager.save(agent.to_session_data) },
          publish: ->(sid, type) { broadcast(sid, { type: type, session_id: sid }) }
        )
        @session_manager.protected_session_ids = -> { @work_service.protected_session_ids }
        @channel_manager = Clacky::Channel::ChannelManager.new(
          session_registry:  @registry,
          session_builder:   method(:build_session),
          run_agent_task:    method(:run_agent_task),
          interrupt_session: method(:interrupt_session),
          # No updated_at: clearing a stale channel_info must not bump the session's
          # position in the newest-first list.
          persist_session:   ->(agent) { @session_manager.save(agent.to_session_data) },
          work_service:      @work_service,
          channel_config:    Clacky::ChannelConfig.load
        )
        @browser_manager = Clacky::BrowserManager.instance
        @skill_loader    = Clacky::SkillLoader.new(working_dir: nil, brand_config: Clacky::BrandConfig.load)
        # Lazy: process-wide MCP registry. Created on first /api/mcp/:name access
        # so test setups that override Dir.home in before-hooks still work.
        @mcp_registry_mutex = Mutex.new
        # Install jobs: job_id => { stage:, progress:, error:, done: }
        @install_jobs       = {}
        @install_jobs_mutex = Mutex.new
        @compressed_bodies       = {}
        @compressed_bodies_mutex = Mutex.new
        @compressed_bodies_bytes = 0
        # Access key authentication:
        # - localhost (127.0.0.1 / ::1) is always trusted; auth is skipped entirely.
        # - Any other bind address requires CLACKY_ACCESS_KEY env var.
        @localhost_only      = local_host?(@host)
        @access_key          = @localhost_only ? nil : resolve_access_key
        @auth_failures       = {}
        @auth_failures_mutex = Mutex.new
        if @localhost_only
          Clacky::Logger.info("[HttpServer] Localhost mode — authentication disabled")
        else
          Clacky::Logger.info("[HttpServer] Public mode — access key authentication ENABLED")
        end
      end

      attr_reader :work_service

      def start
        @start_time = Time.now
        # One-time migration: move legacy trash contents into file-trash/ subdirectory.
        Clacky::TrashDirectory.migrate_legacy_if_needed

        # Drop the tree a previous backup restore parked next to ~/.clacky.
        sweep_pre_restore_dirs

        # Enable console logging for the server process so log lines are visible
        # in the terminal. Only echo when stderr is a real terminal — under a
        # LaunchAgent it's redirected to the log file, and echoing would write
        # every line twice (Logger already wrote it to that same file).
        Clacky::Logger.console = $stderr.isatty

        Clacky::Logger.info("[HttpServer PID=#{Process.pid}] start() mode=#{@inherited_socket ? 'worker' : 'standalone'} inherited_socket=#{@inherited_socket.inspect} master_pid=#{@master_pid.inspect}")

        # Expose server address and brand name to all child processes (skill scripts, shell commands, etc.)
        # so they can call back into the server without hardcoding the port,
        # and use the correct product name without re-reading brand.yml.
        # CLACKY_SERVER_HOST always points at 127.0.0.1 so child processes hit
        # the loopback listener (no access key required), regardless of bind.
        ENV["CLACKY_SERVER_PORT"]  = @port.to_s
        ENV["CLACKY_SERVER_HOST"]  = "127.0.0.1"
        product_name = Clacky::BrandConfig.load.product_name
        ENV["CLACKY_PRODUCT_NAME"] = (product_name.nil? || product_name.strip.empty?) ? "OpenClacky" : product_name

        # Override WEBrick's built-in signal traps via StartCallback,
        # which fires after WEBrick sets its own INT/TERM handlers.
        # This ensures Ctrl-C always exits immediately.
        #
        # When running as a worker under Master, DoNotListen: true prevents WEBrick
        # from calling bind() on its own — we inject the inherited socket instead.
        server = nil
        webrick_opts = {
          BindAddress:   @host,
          Port:          @port,
          Logger:        WEBrick::Log.new(File::NULL),
          AccessLog:     [],
          # WEBrick resets its status in start(). A TERM during initialization
          # must not resurrect a server whose listeners were already detached.
          StartCallback: proc { server.shutdown if @draining }
        }
        webrick_opts[:DoNotListen] = true if @inherited_socket
        Clacky::Logger.info("[HttpServer PID=#{Process.pid}] WEBrick DoNotListen=#{webrick_opts[:DoNotListen].inspect}")

        server = WEBrick::HTTPServer.new(**webrick_opts)

        # Override WEBrick's signal traps now that `server` is available.
        # On INT/TERM: call server.shutdown; the master bounds process exit.
        # Also stop BrowserManager so the chrome-devtools-mcp node process is killed
        # before this worker exits — otherwise it becomes an orphan and holds port 7070.
        shutdown_once = false
        shutdown_proc = proc do
          next if shutdown_once
          shutdown_once = true
          @draining = true
          @work_service.stop
          # Flip the process-wide cooperative shutdown flag FIRST so agent
          # threads poll it at safe points (stream chunk callbacks, retry
          # loops, main loop) and exit cleanly instead of spinning.
          Clacky::Shutdown.request!(:signal)
          begin
            # Persist in-flight agent sessions BEFORE starting the forced-exit
            # timer, so any new messages added to @history since the last save
            # are on disk before the new worker reads them after a hot restart.
            interrupt_all_agents
            Clacky::Logger.info("[shutdown] step=agents_interrupted")

            # Close active WebSocket connections so their handler threads exit
            # promptly. WEBrick's shutdown does not touch established
            # connections, and a handler parked in IO.select(30) would keep
            # the process from exiting (Ruby waits for every thread after main
            # returns), tripping the master's KILL watchdog.
            @ws_mutex.synchronize do
              @all_ws_conns.each(&:force_close!)
            end
            Clacky::Logger.info("[shutdown] step=ws_closed")

            # Detach the inherited (shared) listen socket BEFORE WEBrick.shutdown
            # so that cleanup_listener does not call shutdown(SHUT_RDWR)+close on
            # it — that would propagate to every process sharing the underlying
            # kernel socket (Master + new worker), breaking subsequent accept()
            # on Linux. macOS's BSD stack tolerates this; Linux does not.
            if @inherited_socket && server.listeners.include?(@inherited_socket)
              server.listeners.delete(@inherited_socket)
              Clacky::Logger.info("[HttpServer PID=#{Process.pid}] detached inherited socket fd=#{@inherited_socket.fileno} before shutdown")
            end
            # Close the loopback listener we created in this worker so the port
            # is freed before the next worker starts (hot restart path).
            if @loopback_listener
              server.listeners.delete(@loopback_listener)
              @loopback_listener.close rescue nil
              @loopback_listener = nil
            end
            t1 = Clacky::ThreadRegistry.spawn(name: "shutdown-stopper-channel") { @channel_manager.stop rescue nil }
            t2 = Clacky::ThreadRegistry.spawn(name: "shutdown-stopper-browser") { Clacky::BrowserManager.instance.stop rescue nil }
            t3 = Clacky::ThreadRegistry.spawn(name: "shutdown-stopper-mcp") { @mcp_registry&.shutdown rescue nil }
            # Share one 1s budget across all three stoppers (parallel), so a
            # slow channel teardown no longer delays browser/MCP cleanup.
            deadline = Time.now + 1.0
            [t1, t2, t3].each { |t| t.join([deadline - Time.now, 0.01].max) }
            Clacky::Logger.info("[shutdown] step=stoppers_stopped")
            # Force-stop any managed thread that refused to exit cooperatively,
            # then report stragglers so stray Thread.new calls get traced.
            # Grace is short: agents were already interrupted+joined above, so
            # anything still alive here is stuck and should be killed promptly.
            Clacky::ThreadRegistry.force_stop!(grace: 0.5)
            Clacky::ThreadRegistry.report_leaks!
            Clacky::Logger.info("[shutdown] step=managed_threads_stopped")
          rescue => e
            Clacky::Logger.error("[shutdown] shutdown_proc raised #{e.class}: #{e.message}")
            Clacky::Logger.error("[shutdown] #{e.backtrace.first(5).join(' | ')}")
          ensure
            # WEBrick's start() joins every request thread (th[:WEBrickThread])
            # with an unbounded join after the accept loop exits. A keep-alive
            # HTTP or WS handler blocked on socket read would pin the main
            # thread — and the process — until the master's KILL fires, so kill
            # those threads right after shutdown to let server.start return.
            Clacky::Logger.info("[shutdown] calling server.shutdown")
            server.shutdown rescue nil
            Thread.list.each { |t| t.kill if t[:WEBrickThread] }
            Clacky::Logger.info("[shutdown] server.shutdown returned")
          end
        end
        # Ruby forbids Mutex#synchronize / Thread#join inside a trap handler
        # (ThreadError: can't be called from trap context), and interrupt_all_agents
        # needs both. So the trap only flips @draining (so /health answers
        # "draining" immediately) and hands the rest to a plain thread, where
        # session persistence and WEBrick shutdown can run normally. GVL makes
        # the shutdown_once check below atomic even if INT+TERM race.
        trap("INT")  { @draining = true; Thread.new { shutdown_proc.call } }
        trap("TERM") { @draining = true; Thread.new { shutdown_proc.call } }

        if @inherited_socket
          server.listeners << @inherited_socket
          Clacky::Logger.info("[HttpServer PID=#{Process.pid}] injected inherited fd=#{@inherited_socket.fileno} listeners=#{server.listeners.map(&:fileno).inspect}")
        else
          Clacky::Logger.info("[HttpServer PID=#{Process.pid}] standalone, WEBrick listeners=#{server.listeners.map(&:fileno).inspect}")
        end

        # When bound to a specific non-loopback address (e.g. 192.168.x.x),
        # local skills using 127.0.0.1 cannot reach the server. Attach an
        # extra loopback listener so child processes (curl in skills, MCP, etc.)
        # can always talk to the server via 127.0.0.1 without an access key.
        # Skipped for 0.0.0.0 (already covers loopback) and for loopback binds.
        @loopback_listener = nil
        if !@localhost_only && @host.to_s != "0.0.0.0"
          begin
            @loopback_listener = TCPServer.new("127.0.0.1", @port)
            @loopback_listener.setsockopt(Socket::SOL_SOCKET, Socket::SO_REUSEADDR, true)
            server.listeners << @loopback_listener
            Clacky::Logger.info("[HttpServer PID=#{Process.pid}] added loopback listener fd=#{@loopback_listener.fileno} on 127.0.0.1:#{@port}")
          rescue Errno::EADDRINUSE, Errno::EACCES => e
            Clacky::Logger.warn("[HttpServer PID=#{Process.pid}] could not add loopback listener on 127.0.0.1:#{@port}: #{e.class}: #{e.message}")
            @loopback_listener = nil
          end
        end

        # Mount API + WebSocket handler (takes priority).
        # Use a custom Servlet so that DELETE/PUT/PATCH requests are not rejected
        # by WEBrick's default method whitelist before reaching our dispatcher.
        dispatcher = self
        servlet_class = Class.new(WEBrick::HTTPServlet::AbstractServlet) do
          define_method(:do_GET)     { |req, res| dispatcher.send(:dispatch, req, res) }
          define_method(:do_POST)    { |req, res| dispatcher.send(:dispatch, req, res) }
          define_method(:do_PUT)     { |req, res| dispatcher.send(:dispatch, req, res) }
          define_method(:do_DELETE)  { |req, res| dispatcher.send(:dispatch, req, res) }
          define_method(:do_PATCH)   { |req, res| dispatcher.send(:dispatch, req, res) }
          define_method(:do_OPTIONS) { |req, res| dispatcher.send(:dispatch, req, res) }
        end
        server.mount("/api", servlet_class)
        server.mount("/ws",  servlet_class)

        # Health check endpoint — no auth, minimal overhead.
        # Docker / orchestrators can probe this to decide container health.
        # Status stays 200 while draining so liveness probes do not kill a worker
        # that is merely handing over; readers must check the status field.
        # pid lets a caller confirm a hot restart actually swapped the worker.
        server.mount_proc("/health") do |_req, res|
          res.status          = 200
          res["Content-Type"] = "application/json"
          state               = @draining ? "draining" : "ok"
          res.body            = %Q({"status":"#{state}","pid":#{Process.pid}})
        end

        # Mount static file handler for the entire web directory.
        # Use mount_proc so we can inject no-cache headers on every response,
        # preventing stale JS/CSS from being served after a gem update.
        #
        # Special case: GET / and GET /index.html are served with server-side
        # rendering — the {{BRAND_NAME}} placeholder is replaced before delivery
        # so the correct brand name appears on first paint with no JS flash.
        file_handler = WEBrick::HTTPServlet::FileHandler.new(server, WEB_ROOT,
                                                             FancyIndexing: false)
        index_html_path = File.join(WEB_ROOT, "index.html")

        server.mount_proc("/") do |req, res|
          if req.path == "/" || req.path == "/index.html"
            brand        = Clacky::BrandConfig.load
            product_name = brand.product_name || "OpenClacky"
            logo_url     = brand.logo_url || "/logo_nav_dark.png"
            logo_hidden  = logo_url.start_with?("http://", "https://") ? 'style="display:none"' : ""
            pure         = req.query["pure"] == "true"
            chat_only    = chat_only_enabled? && !chat_only_admin?(req)
            chat_only_admin = chat_only_enabled? && chat_only_admin?(req)
            html = File.read(index_html_path)
                       .gsub("{{BRAND_NAME}}", product_name)
                       .gsub("{{BRAND_LOGO_URL}}", logo_url)
                       .gsub("{{BRAND_LOGO_HIDDEN}}", logo_hidden)
                       .gsub("{{CHAT_ONLY_FLAG}}", chat_only ? "true" : "false")
                       .gsub("{{CHAT_ONLY_ADMIN_FLAG}}", chat_only_admin ? "true" : "false")
                       .gsub("{{CHAT_ONLY_WELCOME_JSON}}", self.send(:chat_only_welcome_json))
                       .gsub("{{EXT_SCRIPTS}}", pure ? "" : self.send(:webui_ext_script_tags))
            res.status                = 200
            res["Content-Type"]       = "text/html; charset=utf-8"
            # no-cache still revalidates, so a gem update is picked up at once,
            # but the browser no longer throws away the body on every reload.
            res["Cache-Control"]      = "no-cache"
            res.body                  = html
            self.send(:compress_response, req, res)
          elsif req.path.start_with?("/agent_ui/")
            self.send(:serve_agent_ui, req, res)
          elsif req.path.start_with?("/agent_avatar/")
            self.send(:serve_agent_avatar, req, res)
          elsif req.path.start_with?("/ext_ui/")
            self.send(:serve_ext_ui, req, res)
          elsif req.path.start_with?("/preview/p/")
            self.send(:serve_preview_proxy, req, res)
          elsif req.path.start_with?("/preview/f/")
            self.send(:serve_preview_local, req, res)
          elsif req.path == "/preview" || req.path.start_with?("/preview/")
            self.send(:serve_preview, req, res)
          else
            file_handler.service(req, res)
            # WEBrick already sends ETag/Last-Modified; no-store was discarding
            # them, forcing a full re-download of every asset on each reload.
            res["Cache-Control"] = "no-cache"
            res["Pragma"] = nil
            self.send(:compress_response, req, res)
          end
        end

        # Auto-create a default session on startup
        create_default_session

        # Load api backends contributed by ext.yml containers into the shared
        # ApiExtension registry. Each unit mounts at /api/ext/<ext_id>/. Done
        # here (not at gem load) so handlers can resolve session_manager and
        # other host helpers as soon as they are wired up.
        Clacky::ApiExtensionLoader.load_all

        # Static verification of every ext.yml container: unknown keys, bad
        # scopes, dangling agent→panel references, layer-shadow warnings.
        # Errors from the loader itself are already surfaced elsewhere; this
        # pass covers the whole-program checks an author needs to see at boot.
        report_extension_issues

        return if @draining

        # Start the background scheduler
        @scheduler.start
        @work_service.start
        puts "   Scheduler: #{@scheduler.schedules.size} task(s) loaded"

        # Reclaim orphaned Time Machine snapshots (sessions deleted earlier
        # without snapshot cleanup). Runs off-thread so startup stays fast.
        Clacky::ThreadRegistry.spawn(name: "snapshot-cleanup") do
          begin
            n = Clacky::SessionManager.cleanup_orphan_snapshots
            puts "   Snapshots: reclaimed #{n} orphan dir(s)" if n.positive?
          rescue StandardError => e
            Clacky::Logger.error("snapshot_cleanup_error", error: e)
          end
        end

        # Start IM channel adapters (non-blocking — each platform runs in its own thread)
        @channel_manager.start

        # Start browser MCP daemon if browser.yml is configured (non-blocking)
        @browser_manager.start

        server.start unless @draining
      ensure
        @work_service&.stop
        # close only this process's FD, never shutdown the shared kernel socket.
        @inherited_socket.close if @inherited_socket && !@inherited_socket.closed?
      end


      # ── Router ────────────────────────────────────────────────────────────────

      def dispatch(req, res)
        path   = req.path
        method = req.request_method

        Thread.current[:lang] = Clacky::I18n.normalize(req["X-Lang"])

        # CORS preflight — must run BEFORE the access-key guard because a
        # browser preflight carries no credentials (only the
        # Access-Control-Request-* headers). Returning 204 with the allow
        # headers lets cross-origin clients (container behind a domain,
        # third-party UIs) pass the preflight and reach the real request.
        if method == "OPTIONS"
          return handle_cors_preflight(req, res)
        end

        # Access key guard (skip for WebSocket upgrades)
        return unless check_access_key(req, res)

        # WebSocket upgrade — no timeout applied (long-lived connection)
        if websocket_upgrade?(req)
          handle_websocket(req, res)
          return
        end

        # Wrap all REST handlers in a timeout so a hung handler (e.g. infinite
        # recursion in chunk parsing) returns a proper 503 instead of an empty 200.
        #
        # Brand/license endpoints call PlatformHttpClient which retries across two
        # hosts with OPEN_TIMEOUT=8s per attempt × 2 attempts = up to ~16s on the
        # primary alone, before failing over to the fallback domain.  Give them a
        # generous 90s so retry + failover can complete without being cut short.
        timeout_sec = if path.start_with?("/api/brand")
          90
        elsif path.start_with?(Clacky::Server::ApiExtensionDispatcher::MOUNT_PREFIX)
          # api_ext dispatcher applies its own per-route timeout (capped at
          # ApiExtension::MAX_TIMEOUT). Use the upper bound here so the outer
          # guard never cuts a long-running custom handler short.
          Clacky::ApiExtension::MAX_TIMEOUT + 30
        elsif path == "/api/tool/browser"
          30
        elsif path == "/api/exchange-rate"
          20
        elsif path.end_with?("/benchmark")
          20
        elsif path == "/api/media/image"
          # Image generation routes through OpenRouter (chat completions
          # with modalities:["image"]); end-to-end latency is commonly
          # 20-60s and can exceed 2 minutes for or-gpt-image-2-6 under load.
          300
        elsif path == "/api/media/video/status"
          # Single upstream task lookup; returns in well under a second.
          30
        elsif path == "/api/media/video"
          # Video generation (Veo via the gateway) runs an async submit+poll
          # cycle that routinely takes 1-3 minutes and can approach the
          # gateway's 8-minute ceiling. Give the local handler headroom.
          600
        elsif path == "/api/media/audio/speech"
          # Gemini TTS synthesises the whole clip in one upstream call; long
          # inputs can run for minutes. Must exceed the media client's 330s read
          # timeout so the inner layer reports the failure instead of this guard.
          360
        elsif path == "/api/media/audio/transcriptions"
          # Transcription of a full audio file is one long upstream call; the
          # media client waits up to 240s, so leave it room to report failures.
          280
        elsif path == "/api/media/video/understand"
          60
        elsif path == "/api/backup/restore" || path == "/api/backup/run" || path.start_with?("/api/backup/download")
          # Restore (upload + extract + swap), run (packing to disk) and
          # download (packing + streaming a large body) can take minutes.
          600
        elsif path == "/api/store/extension/install"
          10  # now async — just spawns a thread and returns job_id immediately
        elsif path == "/api/store/extension/import"
          # The handler reads the whole zip body synchronously (up to 80MB via
          # parse_multipart_upload) before spawning the worker thread, so this
          # must cover the network read, not just the cheap job handoff.
          60
        elsif path == "/api/store/extension/install/status"
          10
        else
          30
        end
        Timeout.timeout(timeout_sec) do
          _dispatch_rest(req, res)
        end
      rescue Timeout::Error
        Clacky::Logger.warn("[HTTP 503] #{method} #{path} timed out after #{timeout_sec}s")
        json_response(res, 503, { error: "Request timed out" })
      rescue => e
        Clacky::Logger.warn("[HTTP 500] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}")
        json_response(res, 500, { error: e.message })
      end

      def _dispatch_rest(req, res)
        path   = req.path
        method = req.request_method

        # HTTP API extensions declared in an ext.yml container mount at
        # /api/ext/<ext_id>/... Routed through a separate dispatcher so the
        # host's giant case table stays focused on built-in endpoints.
        if path.start_with?(Clacky::Server::ApiExtensionDispatcher::MOUNT_PREFIX)
          return if Clacky::Server::ApiExtensionDispatcher.handle(req, res, http_server: self)
        end

        case [method, path]
        when ["GET",    "/api/sessions"]      then api_list_sessions(req, res)
        when ["POST",   "/api/sessions"]      then api_create_session(req, res)
        when ["POST",   "/api/chat_only/unlock"] then api_chat_only_unlock(req, res)
        when ["GET",    "/api/projects"]      then api_list_projects(res)
        when ["POST",   "/api/projects"]      then api_create_project(req, res)
        when ["GET",    "/api/cron-tasks"]    then api_list_cron_tasks(res)
        when ["POST",   "/api/cron-tasks"]    then api_create_cron_task(req, res)
        when ["GET",    "/api/cron-runs"]     then api_list_cron_runs(req, res)
        when ["GET",    "/api/skills"]         then api_list_skills(res)
        when ["GET",    "/api/agents"]         then api_list_agents(res)
        when ["GET",    "/api/config"]        then api_get_config(req, res)
        when ["GET", "/api/model_prices"]
          promos = Clacky::Server::ModelPromos.fetch
          Clacky::ModelPricing.server_promos = promos
          json_response(res, 200, Clacky::Server::ModelPrices.build(req.query["models"], promos: promos))
        when ["GET",    "/api/config/settings"]  then api_get_settings(res)
        when ["GET",    "/api/exchange-rate"]    then api_exchange_rate(req, res)
        when ["PATCH",  "/api/config/settings"]  then api_update_settings(req, res)
        when ["POST",   "/api/config/models"] then api_add_model(req, res)
        when ["POST",   "/api/config/test"]   then api_test_config(req, res)
        when ["POST",   "/api/config/models/list"] then api_list_models(req, res)
        when ["GET",    "/api/config/oauth"]  then api_oauth_status(req, res)
        when ["POST",   "/api/config/oauth/start"] then api_oauth_start(req, res)
        when ["POST",   "/api/config/oauth/poll"]  then api_oauth_poll(req, res)
        when ["POST",   "/api/config/oauth/probe"] then api_oauth_probe(req, res)
        when ["DELETE", "/api/config/oauth"]  then api_oauth_logout(req, res)
        when ["POST",   "/api/config/reload"] then api_config_reload(req, res)
        when ["POST",   "/api/access_key/reload"] then api_access_key_reload(req, res)
        when ["POST",   "/api/config/media/test"] then api_test_media_config(req, res)
        when ["GET",    "/api/config/media"]  then api_get_media_config(res)
        when ["GET",    "/api/config/ocr"]    then api_get_ocr_config(res)
        when ["PATCH",  "/api/config/ocr"]    then api_update_ocr_config(req, res)
        when ["POST",   "/api/config/ocr/test"] then api_test_ocr_config(req, res)
        when ["GET",    "/api/config/search"] then api_get_search_config(res)
        when ["PATCH",  "/api/config/search"] then api_update_search_config(req, res)
        when ["POST",   "/api/config/search/test"] then api_test_search_config(req, res)
        when ["POST",   "/api/internal/ocr-image"] then api_internal_ocr_image(req, res)
        when ["GET",    "/api/providers"]     then api_list_providers(res)
        when ["GET",    "/api/onboard/status"]    then api_onboard_status(res)
        when ["POST",   "/api/onboard/device/start"] then api_onboard_device_start(req, res)
        when ["POST",   "/api/onboard/device/poll"]  then api_onboard_device_poll(req, res)
        when ["GET",    "/api/browser/status"]    then api_browser_status(res)
        when ["POST",   "/api/browser/configure"]  then api_browser_configure(req, res)
        when ["POST",   "/api/browser/reload"]    then api_browser_reload(res)
        when ["POST",   "/api/browser/toggle"]    then api_browser_toggle(res)
        when ["POST",   "/api/browser/settings"]  then api_browser_settings(req, res)
        when ["GET",    "/api/backup/status"]     then api_backup_status(res)
        when ["POST",   "/api/backup/run"]        then api_backup_run(res)
        when ["GET",    "/api/backup/download"]   then api_backup_download(res)
        when ["GET",    "/api/backup/progress"]   then api_backup_progress(res)
        when ["POST",   "/api/backup/restore"]    then api_backup_restore(req, res)
        when ["POST",   "/api/backup/open-folder"] then api_backup_open_folder(res)
        when ["PATCH",  "/api/backup/config"]     then api_backup_config(req, res)
        when ["POST",   "/api/telemetry"]        then api_telemetry(req, res)
        when ["POST",   "/api/onboard/complete"]  then api_onboard_complete(req, res)
        when ["POST",   "/api/onboard/skip-soul"] then api_onboard_skip_soul(req, res)
        when ["GET",    "/api/store/skills"]          then api_store_skills(res)
        when ["GET",    "/api/store/extensions"]          then api_store_extensions(req, res)
        when ["GET",    "/api/store/extensions/brand"]   then api_store_extensions_brand(req, res)
        when ["GET",    "/api/store/extensions/system"]   then api_store_extensions_system(res)
        when ["GET",    "/api/store/extensions/installed"] then api_store_extensions_installed(res)
        when ["GET",    "/api/store/extensions/local"]     then api_store_extensions_local(res)
        when ["GET",    "/api/store/extension"]       then api_store_extension_detail(req, res)
        when ["POST",   "/api/store/extension/install"]  then api_store_extension_install(req, res)
        when ["POST",   "/api/store/extension/import"]   then api_store_extension_import(req, res)
        when ["GET",    "/api/store/extension/install/status"] then api_store_extension_install_status(req, res)
        when ["POST",   "/api/store/extension/disable"] then api_store_extension_disable(req, res)
        when ["POST",   "/api/store/extension/enable"]  then api_store_extension_enable(req, res)
        when ["POST",   "/api/store/extension/delete-local"] then api_store_extension_delete_local(req, res)
        when ["DELETE", "/api/store/extension"]         then api_store_extension_uninstall(req, res)
        when ["GET",    "/api/brand/status"]      then api_brand_status(res)
        when ["POST",   "/api/brand/activate"]    then api_brand_activate(req, res)
        when ["DELETE", "/api/brand/license"]     then api_brand_deactivate(res)
        when ["GET",    "/api/brand/skills"]      then api_brand_skills(res)
        when ["GET",    "/api/brand"]             then api_brand_info(res)
        when ["GET",    "/api/creator/skills"]    then api_creator_skills(res)
        when ["GET",    "/api/trash"]     then api_trash(req, res)
        when ["POST",   "/api/trash/restore"] then api_trash_restore(req, res)
        when ["DELETE", "/api/trash"]     then api_trash_delete(req, res)
        when ["GET",    "/api/trash/sessions"]     then api_trash_sessions(req, res)
        when ["POST",   "/api/trash/sessions/restore"] then api_trash_session_restore(req, res)
        when ["POST",   "/api/trash/sessions/delete"]  then api_trash_sessions_delete(req, res)
        when ["POST",   "/api/archive/sessions/delete"] then api_archive_sessions_delete(req, res)
        when ["GET",    "/api/profile"]   then api_profile_get(res)
        when ["PUT",    "/api/profile"]   then api_profile_put(req, res)
        when ["GET",    "/api/memories"]  then api_memories_list(res)
        when ["POST",   "/api/memories"]  then api_memories_create(req, res)
        when ["GET",    "/api/channels"]          then api_list_channels(res)
        when ["GET",    "/api/mcp"]               then api_mcp_list(res)
        when ["POST",   "/api/tool/browser"]      then api_tool_browser(req, res)
        when ["POST",   "/api/upload"]            then api_upload_file(req, res)
        when ["POST",   "/api/file-action"]       then api_file_action(req, res)
        when ["GET",    "/api/file/apps"]         then api_file_apps(req, res)
        when ["GET",    "/api/file/default-app"]  then api_file_default_app(req, res)
        when ["GET",    "/api/app-icon"]          then api_app_icon(req, res)
        when ["GET",    "/api/local-image"]       then api_serve_local_image(req, res)
        when ["POST",   "/api/media/image"]       then api_media_image(req, res)
        when ["POST",   "/api/media/video"]       then api_media_video(req, res)
        when ["GET",    "/api/media/video/status"] then api_media_video_status(req, res)
        when ["POST",   "/api/media/audio/speech"] then api_media_audio_speech(req, res)
        when ["POST",   "/api/media/audio/transcriptions"] then api_media_audio_transcriptions(req, res)
        when ["POST",   "/api/media/video/understand"]     then api_media_video_understand(req, res)
        when ["GET",    "/api/media/types"]       then api_media_types(res)
        when ["GET",    "/api/version"]           then api_get_version(res)
        when ["POST",   "/api/version/upgrade"]   then api_upgrade_version(req, res)
        when ["POST",   "/api/restart"]           then api_restart(req, res)
        when ["GET",    "/api/billing/summary"]   then api_billing_summary(req, res)
        when ["GET",    "/api/billing/balance"]   then api_billing_balance(res)
        when ["GET",    "/api/billing/daily"]     then api_billing_daily(req, res)
        when ["GET",    "/api/billing/records"]   then api_billing_records(req, res)
        when ["GET",    "/api/billing/sessions"]  then api_billing_sessions(req, res)
        when ["DELETE", "/api/billing/clear"]     then api_billing_clear(req, res)
        when ["POST",   "/api/ui/open_aside"]       then api_ui_open_aside(req, res)
        when ["POST",   "/api/ui/show_ext_refresh"] then api_ui_show_ext_refresh(req, res)
        when ["PATCH",  "/api/sessions/:id/model"] then api_switch_session_model(req, res)
        when ["PATCH",  "/api/sessions/:id/working_dir"] then api_change_session_working_dir(req, res)
        else
          if method == "POST" && path.match?(%r{^/api/channels/[^/]+/send$})
            platform = path.sub("/api/channels/", "").sub("/send", "")
            api_send_channel_message(platform, req, res)
          elsif method == "GET" && path.match?(%r{^/api/channels/group_history/})
            chat_id = URI.decode_www_form_component(path.sub("/api/channels/group_history/", ""))
            api_group_history(chat_id, res)
          elsif method == "GET" && path.match?(%r{^/api/channels/[^/]+/users$})
            platform = path.sub("/api/channels/", "").sub("/users", "")
            api_list_channel_users(platform, req, res)
          elsif method == "GET" && path.match?(%r{^/api/channels/feishu/chats$})
            api_feishu_chats(req, res)
          elsif method == "GET" && path.match?(%r{^/api/channels/feishu/chats/[^/]+/members$})
            chat_id = URI.decode_www_form_component(path[%r{^/api/channels/feishu/chats/([^/]+)/members$}, 1])
            api_feishu_chat_members(chat_id, req, res)
          elsif method == "GET" && path.match?(%r{^/api/channels/feishu/recent_users$})
            api_feishu_recent_users(req, res)
          elsif method == "PUT" && path.match?(%r{^/api/channels/[^/]+/blocked_users$})
            platform = path.sub("/api/channels/", "").sub("/blocked_users", "")
            api_set_blocked_users(platform, req, res)
          elsif method == "POST" && path.match?(%r{^/api/channels/qq/qr/start$})
            api_qq_qr_start(req, res)
          elsif method == "POST" && path.match?(%r{^/api/channels/qq/qr/poll$})
            api_qq_qr_poll(req, res)
          elsif method == "POST" && path == "/api/channels/wecom/qr/start"
            api_wecom_qr_start(req, res)
          elsif method == "POST" && path == "/api/channels/wecom/qr/poll"
            api_wecom_qr_poll(req, res)
          elsif method == "POST" && path.match?(%r{^/api/channels/[^/]+/test$})
            platform = path.sub("/api/channels/", "").sub("/test", "")
            api_test_channel(platform, req, res)
          elsif method == "DELETE" && path.match?(%r{^/api/channels/[^/]+/instances/[^/]+$})
            rest        = path.sub("/api/channels/", "")
            platform    = rest.split("/").first
            instance_id = URI.decode_www_form_component(rest.split("/").last)
            api_delete_channel(platform, res, instance_id)
          elsif method == "PATCH" && path.match?(%r{^/api/channels/[^/]+/instances/[^/]+$})
            rest        = path.sub("/api/channels/", "")
            platform    = rest.split("/").first
            instance_id = URI.decode_www_form_component(rest.split("/").last)
            api_rename_channel(platform, instance_id, req, res)
          elsif method == "PATCH" && path == "/api/channels/status_messages"
            api_channel_status_messages(req, res)
          elsif method == "PATCH" && path == "/api/channels/process_messages"
            api_channel_process_messages(req, res)
          elsif method == "PATCH" && path == "/api/channels/progress_cards"
            api_channel_progress_cards(req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/channels/[^/]+/enabled$})
            platform = path.sub("/api/channels/", "").sub("/enabled", "")
            api_toggle_channel(platform, req, res)
          elsif method == "POST" && path.start_with?("/api/channels/")
            platform = path.sub("/api/channels/", "")
            api_save_channel(platform, req, res)
          elsif method == "DELETE" && path.start_with?("/api/channels/")
            platform = path.sub("/api/channels/", "")
            api_delete_channel(platform, res)
          elsif method == "POST" && path.match?(%r{^/api/mcp/[^/]+/probe$})
            name = path.sub("/api/mcp/", "").sub("/probe", "")
            api_mcp_probe(name, res)
          elsif method == "GET" && path.match?(%r{^/api/mcp/[^/]+/tools$})
            name = path.sub("/api/mcp/", "").sub("/tools", "")
            api_mcp_tools(name, res)
          elsif method == "POST" && path.match?(%r{^/api/mcp/[^/]+/call$})
            name = path.sub("/api/mcp/", "").sub("/call", "")
            api_mcp_call(name, req, res)
          elsif method == "POST" && path == "/api/mcp"
            api_mcp_create(req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/mcp/[^/]+/enabled$})
            name = path.sub("/api/mcp/", "").sub("/enabled", "")
            api_mcp_toggle(name, req, res)
          elsif method == "PUT" && path.match?(%r{^/api/mcp/[^/]+$})
            name = path.sub("/api/mcp/", "")
            api_mcp_update(name, req, res)
          elsif method == "DELETE" && path.match?(%r{^/api/mcp/[^/]+$})
            name = path.sub("/api/mcp/", "")
            api_mcp_delete(name, req, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/skills$})
            session_id = path.sub("/api/sessions/", "").sub("/skills", "")
            api_session_skills(session_id, res)
          elsif method == "GET" && path.match?(%r{^/api/agents/[^/]+/skills$})
            agent_id = path[%r{^/api/agents/([^/]+)/skills$}, 1]
            api_agent_skills(agent_id, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/git/[a-z]+$})
            session_id = path[%r{^/api/sessions/([^/]+)/git/}, 1]
            action     = path[%r{/git/([a-z]+)$}, 1]
            api_session_git(session_id, action, req, res)
          elsif method == "POST" && path.match?(%r{^/api/sessions/[^/]+/git/restore$})
            session_id = path[%r{^/api/sessions/([^/]+)/git/}, 1]
            api_session_git_restore(session_id, req, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/time_machine$})
            session_id = path.sub("/api/sessions/", "").sub("/time_machine", "")
            api_session_time_machine(session_id, res)
          elsif method == "POST" && path.match?(%r{^/api/sessions/[^/]+/time_machine/switch$})
            session_id = path[%r{^/api/sessions/([^/]+)/time_machine/}, 1]
            api_session_time_machine_switch(session_id, req, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/time_machine/\d+/diff$})
            session_id = path[%r{^/api/sessions/([^/]+)/time_machine/}, 1]
            task_id    = path[%r{/time_machine/(\d+)/diff$}, 1].to_i
            api_session_time_machine_diff(session_id, task_id, req, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/time_machine/\d+/restore_preview$})
            session_id = path[%r{^/api/sessions/([^/]+)/time_machine/}, 1]
            task_id    = path[%r{/time_machine/(\d+)/restore_preview$}, 1].to_i
            api_session_time_machine_restore_preview(session_id, task_id, res)
          elsif method == "GET" && path == "/api/dirs"
            api_browse_dirs(req, res)
          elsif method == "POST" && path == "/api/dirs/mkdir"
            api_dirs_mkdir(req, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/files$})
            session_id = path.sub("/api/sessions/", "").sub("/files", "")
            api_session_files(session_id, req, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/export$})
            session_id = path.sub("/api/sessions/", "").sub("/export", "")
            api_export_session(session_id, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+/messages$})
            session_id = path.sub("/api/sessions/", "").sub("/messages", "")
            api_session_messages(session_id, req, res)
          elsif method == "GET" && path.match?(%r{^/api/sessions/[^/]+$})
            session_id = path.sub("/api/sessions/", "")
            api_get_session(session_id, res)
          elsif method == "PATCH" && path.match?(%r{^/api/sessions/[^/]+$})
            session_id = path.sub("/api/sessions/", "")
            api_rename_session(session_id, req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/sessions/[^/]+/project$})
            session_id = path.sub("/api/sessions/", "").sub("/project", "")
            api_update_session_project(session_id, req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/sessions/[^/]+/permission_mode$})
            session_id = path.split("/")[3]
            api_switch_session_permission_mode(session_id, req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/sessions/[^/]+/model$})
            session_id = path.sub("/api/sessions/", "").sub("/model", "")
            api_switch_session_model(session_id, req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/sessions/[^/]+/reasoning_effort$})
            session_id = path.sub("/api/sessions/", "").sub("/reasoning_effort", "")
            api_switch_session_reasoning_effort(session_id, req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/sessions/[^/]+/submodel$})
            session_id = path.sub("/api/sessions/", "").sub("/submodel", "")
            api_switch_session_submodel(session_id, req, res)
          elsif method == "POST" && path.match?(%r{^/api/sessions/[^/]+/benchmark$})
            session_id = path.sub("/api/sessions/", "").sub("/benchmark", "")
            api_benchmark_session_models(session_id, req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/sessions/[^/]+/working_dir$})
            session_id = path.sub("/api/sessions/", "").sub("/working_dir", "")
            api_change_session_working_dir(session_id, req, res)
          elsif method == "POST" && path.match?(%r{^/api/sessions/[^/]+/fork$})
            session_id = path.sub("/api/sessions/", "").sub("/fork", "")
            api_fork_session(session_id, req, res)
          elsif method == "DELETE" && path.start_with?("/api/sessions/")
            session_id = path.sub("/api/sessions/", "")
            api_delete_session(session_id, res)
          elsif method == "DELETE" && path.match?(%r{^/api/trash/sessions/[^/]+$})
            session_id = path.sub("/api/trash/sessions/", "")
            api_trash_session_delete_one(session_id, res)
          elsif method == "POST" && path.match?(%r{^/api/config/models/[^/]+/default$})
            id = path.sub("/api/config/models/", "").sub("/default", "")
            api_set_default_model(id, res)
          elsif method == "PATCH" && path.match?(%r{^/api/config/models/[^/]+$})
            id = path.sub("/api/config/models/", "")
            api_update_model(id, req, res)
          elsif method == "DELETE" && path.match?(%r{^/api/config/models/[^/]+$})
            id = path.sub("/api/config/models/", "")
            api_delete_model(id, res)
          elsif method == "PATCH" && path.match?(%r{^/api/config/media/(image|video|audio|stt|video_understanding)$})
            kind = path.sub("/api/config/media/", "")
            api_update_media_config(kind, req, res)
          elsif method == "POST" && path.match?(%r{^/api/cron-tasks/[^/]+/run$})
            name = URI.decode_www_form_component(path.sub("/api/cron-tasks/", "").sub("/run", ""))
            api_run_cron_task(name, res)
          elsif method == "PATCH" && path.match?(%r{^/api/cron-tasks/[^/]+$})
            name = URI.decode_www_form_component(path.sub("/api/cron-tasks/", ""))
            api_update_cron_task(name, req, res)
          elsif method == "DELETE" && path.match?(%r{^/api/cron-tasks/[^/]+$})
            name = URI.decode_www_form_component(path.sub("/api/cron-tasks/", ""))
            api_delete_cron_task(name, res)
          elsif method == "DELETE" && path.match?(%r{^/api/cron-runs/[^/]+$})
            api_delete_cron_run(URI.decode_www_form_component(path.sub("/api/cron-runs/", "")), res)
          elsif method == "PATCH" && path.match?(%r{^/api/skills/[^/]+/toggle$})
            name = URI.decode_www_form_component(path.sub("/api/skills/", "").sub("/toggle", ""))
            api_toggle_skill(name, req, res)
          elsif method == "GET" && path.match?(%r{^/api/skills/[^/]+/content$})
            name = URI.decode_www_form_component(path.sub("/api/skills/", "").sub("/content", ""))
            api_skill_content_get(name, res)
          elsif method == "PUT" && path.match?(%r{^/api/skills/[^/]+/content$})
            name = URI.decode_www_form_component(path.sub("/api/skills/", "").sub("/content", ""))
            api_skill_content_update(name, req, res)
          elsif method == "DELETE" && path.match?(%r{^/api/skills/[^/]+$})
            name = URI.decode_www_form_component(path.sub("/api/skills/", ""))
            api_delete_skill(name, res)
          elsif method == "DELETE" && path.match?(%r{^/api/brand/skills/[^/]+$})
            slug = URI.decode_www_form_component(path.sub("/api/brand/skills/", ""))
            api_delete_brand_skill(slug, res)
          elsif method == "POST" && path.match?(%r{^/api/brand/skills/[^/]+/install$})
            slug = URI.decode_www_form_component(path.sub("/api/brand/skills/", "").sub("/install", ""))
            api_brand_skill_install(slug, req, res)
          elsif method == "POST" && path.match?(%r{^/api/my-skills/[^/]+/publish$})
            name = URI.decode_www_form_component(path.sub("/api/my-skills/", "").sub("/publish", ""))
            api_publish_my_skill(name, req, res)
          elsif method == "DELETE" && path.match?(%r{^/api/my-skills/[^/]+$})
            name = URI.decode_www_form_component(path.sub("/api/my-skills/", ""))
            api_unpublish_my_skill(name, res)
          elsif method == "GET" && path.match?(%r{^/api/memories/[^/]+$})
            filename = URI.decode_www_form_component(path.sub("/api/memories/", ""))
            api_memories_get(filename, res)
          elsif method == "PUT" && path.match?(%r{^/api/memories/[^/]+$})
            filename = URI.decode_www_form_component(path.sub("/api/memories/", ""))
            api_memories_update(filename, req, res)
          elsif method == "DELETE" && path.match?(%r{^/api/memories/[^/]+$})
            filename = URI.decode_www_form_component(path.sub("/api/memories/", ""))
            api_memories_delete(filename, res)
          elsif method == "GET" && path.match?(%r{^/api/projects/[^/]+/git$})
            project_id = path.sub("/api/projects/", "").sub("/git", "")
            api_project_git(project_id, req, res)
          elsif method == "POST" && path.match?(%r{^/api/projects/[^/]+/git/checkout$})
            project_id = path.sub("/api/projects/", "").sub("/git/checkout", "")
            api_project_git_checkout(project_id, req, res)
          elsif method == "PATCH" && path.match?(%r{^/api/projects/[^/]+$})
            project_id = path.sub("/api/projects/", "")
            api_update_project(project_id, req, res)
          elsif method == "POST" && path.match?(%r{^/api/projects/[^/]+/sessions/archive$})
            project_id = path.sub("/api/projects/", "").sub("/sessions/archive", "")
            api_archive_project_sessions(project_id, res)
          elsif method == "DELETE" && path.match?(%r{^/api/projects/[^/]+/sessions$})
            project_id = path.sub("/api/projects/", "").sub("/sessions", "")
            api_delete_project_sessions(project_id, res)
          elsif method == "DELETE" && path.match?(%r{^/api/projects/[^/]+$})
            project_id = path.sub("/api/projects/", "")
            api_delete_project(project_id, res)
          else
            not_found(res)
          end
        end
      end

      # ── REST API ──────────────────────────────────────────────────────────────

      def api_list_sessions(req, res)
        query        = URI.decode_www_form(req.query_string.to_s).to_h
        limit        = [query["limit"].to_i.then { |n| n > 0 ? n : 15 }, 50].min
        before       = query["before"].to_s.strip.then  { |v| v.empty? ? nil : v }
        before_id    = query["before_id"].to_s.strip.then { |v| v.empty? ? nil : v }
        q            = query["q"].to_s.strip.then       { |v| v.empty? ? nil : v }
        q_scope      = query["q_scope"].to_s.strip.then { |v| %w[name content].include?(v) ? v : "name" }
        date         = query["date"].to_s.strip.then    { |v| v.empty? ? nil : v }
        type         = query["type"].to_s.strip.then    { |v| v.empty? ? nil : v }
        exclude_type = query["exclude_type"].to_s.split(",").map(&:strip).reject(&:empty?).then { |v| v.empty? ? nil : v }
        archived     = %w[1 true yes].include?(query["archived"].to_s.strip.downcase)
        # Backward-compat: ?source=<x> and ?profile=coding → type
        type ||= query["profile"].to_s.strip.then { |v| v.empty? ? nil : v }
        type ||= query["source"].to_s.strip.then  { |v| v.empty? ? nil : v }

        # Paginated "load more" (before set) only fills the regular session list;
        # project sessions already arrive via the first-page WS payload and render
        # in the project section, so they must not eat into this page's quota.
        # Search (no before) keeps the original semantics: without a type filter
        # it may still match project sessions.
        #
        # The archive view is the exception: it groups archived sessions by
        # project by hand, so project membership must survive both filters.
        exclude_project = archived ? false : (before ? true : !!type)
        sessions = @registry.list(limit: limit + 1, before: before, before_id: before_id, q: q, q_scope: q_scope, date: date, type: type, exclude_type: exclude_type, exclude_project: exclude_project, archived: archived)

        pinned_part, non_pinned_part = sessions.partition { |s| s[:pinned] }
        has_more = non_pinned_part.size > limit
        non_pinned_part = non_pinned_part.first(limit)
        sessions = pinned_part + non_pinned_part

        payload = { sessions: sessions, has_more: has_more, next_cursor: non_pinned_part.last&.dig(:cursor),
                    groups: @registry.group_stats_all }
        # The archive page offers "delete all", so it needs the size of the whole
        # archive — the paged `sessions` array only ever shows one page of it.
        payload[:archived_count] = @registry.archived_count if archived

        json_response(res, 200, payload)
      end

      # GET /api/sessions/:id — fetch a single session by id (memory + disk merged).
      # Used by the frontend Router when navigating to a session that isn't in
      # the paged sidebar list (search results, URL deep links, share links,
      # browser back/forward, external notifications, etc.).
      def api_get_session(session_id, res)
        row = @registry.snapshot(session_id)
        return json_response(res, 404, { error: "Session not found" }) unless row
        json_response(res, 200, { session: row })
      end

      def api_create_session(req, res)
        body = parse_json_body(req)
        name = body["name"]
        return json_response(res, 400, { error: "name is required" }) if name.nil? || name.strip.empty?

        # Optional source; defaults to :manual. Sources:
        #   manual  — user-created session
        #   channel — inbound messaging-channel conversation
        #   cron    — scheduled task run
        #   setup   — skill that installs or wires something up
        #             (e.g. /onboard, /browser-setup, /channel-manager)
        #   skill   — skill launched on demand (e.g. /cron-task-creator, /skill-add)
        raw_source = body["source"].to_s.strip
        source = %w[manual cron channel setup skill].include?(raw_source) ? raw_source.to_sym : :manual

        # Optional agent_profile. Left empty here: build_session decides which
        # agent to use from the source (setup / skill / cron always run as the
        # general agent, everything else follows the configured default).
        # agent_profiles lists ordered candidates (skills bound to several
        # agents); the first loadable profile wins.
        profile = body["agent_profile"].to_s.strip
        candidate_profiles = Array(body["agent_profiles"]).map { |p| p.to_s.strip }
                                                         .reject { |p| p.empty? || p == "all" }
                                                         .uniq
        resolved_profile, profile_error = resolve_session_agent_profile(profile, candidate_profiles)
        return json_response(res, 422, profile_error) if profile_error
        profile = resolved_profile

        raw_dir = body["working_dir"].to_s.strip
        working_dir = raw_dir.empty? ? default_working_dir : File.expand_path(raw_dir)

        # Optional model override — passed as a stable model id (matches the
        # id returned by GET /api/config). Name-based override was removed:
        # a bare model name can't disambiguate between entries from different
        # providers (e.g. "deepseek-v4-pro" on DeepSeek direct vs its dsk-*
        # alias on OpenClacky/Bedrock), and mutating current_model["model"]
        # kept the wrong api_key / base_url / api format, producing
        # "unknown model" errors at the provider.
        model_id_override = body["model_id"].to_s.strip
        model_id_override = nil if model_id_override.empty?

        if model_id_override && !@agent_config.models.any? { |m| m["id"] == model_id_override }
          return json_response(res, 400, { error: "Model not found in configuration" })
        end

        # Clamped below like the switch endpoint — a draft outlives model changes.
        reasoning_raw = body["reasoning_effort"].to_s.strip

        # Optional sub-model pin under the chosen card (same name the session
        # page sends to PATCH /api/sessions/:id/submodel). Checked before the
        # session exists so a bad pick can't leave a stray session behind.
        sub_model = body["sub_model"].to_s.strip
        sub_model = nil if sub_model.empty?
        if sub_model
          card = model_id_override ? @agent_config.models.find { |m| m["id"] == model_id_override } : @agent_config.current_model
          provider_id = @agent_config.provider_id_for(card)
          allowed = provider_id ? Clacky::Providers.models(provider_id) : []
          if allowed.empty?
            return json_response(res, 400, { error: "Current model has no provider preset; sub-model switching unavailable" })
          end
          unless allowed.include?(sub_model)
            return json_response(res, 400, { error: "Sub-model '#{sub_model}' not listed under provider '#{provider_id}'" })
          end
        end

        # Optional project association — validate the project exists if provided
        project_id_override = body["project_id"].to_s.strip
        project_id_override = nil if project_id_override.empty?
        if project_id_override && @project_manager.find(project_id_override).nil?
          return json_response(res, 400, { error: "Project not found" })
        end

        # If no explicit working_dir was given but the project has one, inherit it.
        if raw_dir.empty? && project_id_override
          project = @project_manager.find(project_id_override)
          if project && project[:working_dir].to_s.strip != ""
            working_dir = File.expand_path(project[:working_dir])
          end
        end

        # Create working directory if it doesn't exist
        # Allow multiple sessions in the same directory
        FileUtils.mkdir_p(working_dir)

        session_id = build_session(name: name, working_dir: working_dir, profile: profile, source: source, model_id: model_id_override)

        # Apply what build_session doesn't take as keywords, then save once.
        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        if agent
          dirty = false
          if project_id_override
            agent.project_id = project_id_override
            dirty = true
          end
          if sub_model
            agent.set_session_sub_model(sub_model)
            dirty = true
          end
          unless reasoning_raw.empty?
            agent.reasoning_effort = reasoning_raw
            dirty = true
          end
          if sub_model || !reasoning_raw.empty?
            # Unreachable stops collapse to a neighbour; unknown input to the default.
            carried = Clacky::ReasoningLevels.clamp(agent.current_model_info&.dig(:model), agent.reasoning_effort)
            agent.reasoning_effort = carried || Clacky::Agent::REASONING_DEFAULT
          end
          @session_manager.save(agent.to_session_data(updated_at: Time.now)) if dirty
        end

        broadcast_session_update(session_id, created: true)
        json_response(res, 201, { session: @registry.session_summary(session_id) })
      end

      # Pick the first loadable agent profile from the explicit profile or its
      # ordered candidates. Returns [profile, nil] on success, [nil, payload]
      # when every option is unavailable (or the explicit profile is missing).
      private def resolve_session_agent_profile(profile, candidate_profiles)
        return [profile, nil] if profile.empty? && candidate_profiles.empty?

        explicit = !profile.empty?
        ids = explicit ? [profile] : candidate_profiles
        # Refresh extension state so a just-disabled agent is not served from
        # the stale cached scan.
        Clacky::ExtensionLoader.load_all
        chosen = ids.find { |id| Clacky::AgentProfile.available?(id) }
        return [chosen, nil] if chosen

        extension = ids.map { |id| Clacky::ExtensionLoader.disabled_extension_for_agent(id) }.compact.first
        params = explicit ? { agent: profile } : { agents: ids }
        params[:extension] = extension if extension
        error = explicit ? "Agent profile '#{profile}' is unavailable" : "No available agent profile for this session"
        [nil, { code: "agent_unavailable", params: params, error: error }]
      end

      # Auto-restore persisted sessions (or create a fresh default) when the server starts.
      # Skipped when no API key is configured (onboard flow will handle it).
      #
      # Strategy: load the most recent sessions from ~/.clacky/sessions/ for the
      # current working directory and restore them into @registry so their IDs are
      # stable across restarts (frontend hash stays valid). If no persisted sessions
      # exist, fall back to creating a brand-new default session.
      def create_default_session
        return unless @agent_config.models_configured?

        # Restore up to 2 sessions per source type from disk. Earlier this was
        # 5/source (≤20 sessions), which exceeded max_idle_agents=10 and caused
        # the first user message after a restart to spend several seconds in
        # evict_excess_idle! serializing 10+ sessions back to disk. 2/source
        # keeps the most-recent items hot for fast switch without blowing the
        # idle budget.
        @registry.restore_from_disk(n: 2)

        # If nothing was restored (no persisted sessions), create a fresh default.
        unless @registry.list(limit: 1).any?
          working_dir = default_working_dir
          FileUtils.mkdir_p(working_dir) unless Dir.exist?(working_dir)
          build_session(name: "Session 1", working_dir: working_dir)
        end
      end

      # GET /api/exchange-rate?from=USD&to=CNY
      # Fetches the latest exchange rate on demand. The browser still owns the
      # saved preference in localStorage; this API is only a lightweight proxy
      # that avoids CORS issues and normalizes provider responses.
      def api_exchange_rate(req, res)
        query = URI.decode_www_form(req.query_string.to_s).to_h
        from  = normalize_currency_code(query["from"], fallback: "USD")
        to    = normalize_currency_code(query["to"], fallback: "CNY")

        unless from && to
          return json_response(res, 400, { error: "from and to must be 3-letter currency codes" })
        end

        data = fetch_exchange_rate(from, to)
        json_response(res, 200, data)
      rescue StandardError => e
        Clacky::Logger.warn("[ExchangeRate] failed: #{e.class}: #{e.message}")
        json_response(res, 502, { error: "Failed to fetch exchange rate" })
      end

      def normalize_currency_code(value, fallback:)
        code = value.to_s.strip.upcase
        code = fallback if code.empty?
        code.match?(/\A[A-Z]{3}\z/) ? code : nil
      end

      def fetch_exchange_rate(from, to)
        fetch_open_exchange_rate(from, to)
      rescue StandardError => primary_error
        Clacky::Logger.warn("[ExchangeRate] primary source failed: #{primary_error.message}")
        fetch_frankfurter_exchange_rate(from, to)
      end

      def fetch_open_exchange_rate(from, to)
        data = fetch_exchange_rate_json("#{EXCHANGE_RATE_PRIMARY_BASE_URL}/#{URI.encode_www_form_component(from)}")
        raise "open.er-api.com returned #{data["result"] || "unknown"}" unless data["result"] == "success"

        rate = positive_float(data.dig("rates", to))
        raise "open.er-api.com missing #{to} rate" unless rate

        updated_at = data["time_last_update_utc"].to_s
        {
          from: from,
          to: to,
          rate: rate,
          date: parse_exchange_rate_date(updated_at),
          updated_at: updated_at,
          source: "open.er-api.com"
        }
      end

      def fetch_frankfurter_exchange_rate(from, to)
        query = URI.encode_www_form("from" => from, "to" => to)
        data  = fetch_exchange_rate_json("#{EXCHANGE_RATE_FALLBACK_URL}?#{query}")

        rate = positive_float(data.dig("rates", to))
        raise "frankfurter.app missing #{to} rate" unless rate

        {
          from: from,
          to: to,
          rate: rate,
          date: data["date"].to_s,
          updated_at: data["date"].to_s,
          source: "frankfurter.app"
        }
      end

      def fetch_exchange_rate_json(url)
        uri = URI(url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = 5
        http.read_timeout = 8

        req = Net::HTTP::Get.new(uri.request_uri, "Accept" => "application/json")
        response = http.request(req)
        raise "HTTP #{response.code}" unless response.is_a?(Net::HTTPSuccess)

        JSON.parse(response.body.to_s)
      end

      def positive_float(value)
        rate = Float(value)
        rate.positive? ? rate : nil
      rescue ArgumentError, TypeError
        nil
      end

      def parse_exchange_rate_date(value)
        return "" if value.to_s.strip.empty?

        Date.parse(value.to_s).iso8601
      rescue ArgumentError
        ""
      end

      # ── Onboard API ───────────────────────────────────────────────────────────

      # GET /api/onboard/status
      # Phase "key_setup"  → no API key configured yet
      # Phase "soul_setup" → key configured, but ~/.clacky/agents/SOUL.md missing
      # needs_onboard: false → fully set up
      def api_onboard_status(res)
        if !@agent_config.models_configured?
          json_response(res, 200, { needs_onboard: true, phase: "key_setup" })
        else
          json_response(res, 200, { needs_onboard: false })
        end
      end

      # POST /api/onboard/device/start
      # Kicks off a device-authorization flow against the platform. Returns the
      # device_code (held by the client for polling) plus the user-facing
      # verification URL the browser should open.
      def api_onboard_device_start(req, res)
        client = Clacky::PlatformHttpClient.new
        result = client.post("/api/v1/device/authorize", {
          device_id:   onboard_device_id,
          device_info: { os: RUBY_PLATFORM, hostname: Socket.gethostname, app_version: Clacky::VERSION }
        })

        if result[:success]
          data = result[:data]
          json_response(res, 200, {
            ok:                        true,
            device_code:               data["device_code"],
            user_code:                 data["user_code"],
            verification_uri:          data["verification_uri"],
            verification_uri_complete: data["verification_uri_complete"],
            interval:                  data["interval"] || 5
          })
        else
          json_response(res, 502, { ok: false, error: result[:error] })
        end
      end

      # POST /api/onboard/device/poll  { device_code }
      # Polls the platform once. While pending, returns { status: "pending" }.
      # On approval, persists the issued key into agent_config and returns
      # { status: "approved" } so the frontend can proceed to the onboard session.
      def api_onboard_device_poll(req, res)
        body        = parse_json_body(req) || {}
        device_code = body["device_code"].to_s
        if device_code.empty?
          return json_response(res, 422, { ok: false, error: "device_code is required" })
        end

        client = Clacky::PlatformHttpClient.new
        result = client.post("/api/v1/device/token", { device_code: device_code })
        data   = result[:data] || {}
        status = data["status"]

        if result[:success] && status == "approved"
          persist_onboard_model(
            api_key:  data["api_key"],
            base_url: data["base_url"],
            model:    data["default_model"]
          ) if data["api_key"]
          if data["device_token"]
            Clacky::Identity.load.bind!(
              device_token: data["device_token"],
              user_id:      data["user_id"]
            )
          end
          json_response(res, 200, {
            ok:            true,
            status:        "approved",
            default_model: data["default_model"]
          })
        elsif status == "pending"
          json_response(res, 200, { ok: true, status: "pending" })
        else
          # denied / expired / consumed / network error — surface to the client.
          json_response(res, 200, {
            ok:     false,
            status: status || "error",
            error:  result[:error]
          })
        end
      end

      # Stable per-machine id for the onboarding device flow. Independent of the
      # brand/license device_id — onboarding can happen before any license.
      private def onboard_device_id
        components = [Socket.gethostname, ENV["USER"] || ENV["USERNAME"] || "", RUBY_PLATFORM]
        Digest::SHA256.hexdigest(components.join(":"))
      end

      # Persist a device-flow-issued model as the default and re-anchor current_*.
      private def persist_onboard_model(api_key:, base_url:, model:)
        @agent_config.models.each { |m| m.delete("type") if m["type"] == "default" }
        entry = {
          "id"               => SecureRandom.uuid,
          "model"            => model,
          "base_url"         => base_url,
          "api_key"          => api_key,
          "anthropic_format" => false,
          "type"             => "default"
        }
        @agent_config.models << entry
        @agent_config.current_model_id    = entry["id"]
        @agent_config.current_model_index = @agent_config.models.length - 1
        @agent_config.save
      end

      # Build the full <script> payload injected at {{EXT_SCRIPTS}}:
      #   1. ext.yml containers  — panel view.js served from /ext_ui/
      #      (also triggers ExtensionLoader.load_all, refreshing @last_result)
      #   2. panel→agents registry (which agent profiles reference each panel)
      #      (reads last_result — must come AFTER container_ext_script_tags so
      #       it sees the freshly scanned result, not a stale one)
      #   3. agent-scoped UI     — user ~/.clacky/agents/<name>/webui/**/*.js (data-agent)
      # Never raises.
      private def webui_ext_script_tags
        [
          container_ext_script_tags,
          panel_agents_script,
          ext_contributions_script,
          agent_webui_script_tags,
        ].reject(&:empty?).join("\n")
      end

      # Container extensions (ext.yml): inject each declared panel's view.js.
      # Visibility is entirely driven by `agent.panels: [id]` references in
      # profile.yml / ext.yml agents (see `panel_agents_map`). A panel that no
      # agent references stays hidden — panels never mount themselves.
      # Served from /ext_ui/<ext_id>/<rel> with no-cache (revalidate on every
      # load) so edits go live on page refresh. Never raises.
      private def container_ext_script_tags
        result = Clacky::ExtensionLoader.load_all
        result.panels.map do |unit|
          rel      = unit.spec["view"]
          ext_id   = "ext/#{unit.ext_id}/#{unit.id}"
          panel_id = "#{unit.ext_id}/#{unit.id}"
          src      = "/ext_ui/#{unit.ext_id}/#{rel}"
          # Layer rides along so the web UI can group panels into "tools"
          # (built-in) vs "extensions" (installed / self-made) in the picker.
          "<script>Clacky.ext._extBegin(#{ext_id.to_json}, #{nil.to_json}, #{panel_id.to_json}, #{unit.layer.to_s.to_json})</script>" \
            "<script src=#{src.to_json} data-ext-id=#{ext_id.to_json}></script>" \
            "<script>Clacky.ext._extEnd()</script>"
        end.join("\n")
      rescue StandardError => e
        Clacky::Logger.warn("[ExtensionLoader] panel injection failed: #{e.message}")
        ""
      end

      # Inline script registering the panel→agents map (which agent profiles
      # reference each official panel, from their profile.yml `panels:`).
      private def panel_agents_script
        map = panel_agents_map
        return "" if map.empty?

        "<script>Clacky.ext.registerPanelAgents(#{map.to_json})</script>"
      end

      # Inline script mapping agent id => the panels & skills its extension
      # contributes (straight from ext.yml). Built-in extensions are excluded so
      # the new-session page only advertises what a third-party agent adds.
      private def ext_contributions_script
        map = ext_contributions_map
        return "" if map.empty?

        "<script>Clacky.ext.registerAgentContributions(#{map.to_json})</script>"
      end

      private def ext_contributions_map
        result = Clacky::ExtensionLoader.load_all
        by_ext = Hash.new { |h, k| h[k] = { "panels" => [], "skills" => [] } }
        label = lambda do |unit|
          { "id" => unit.id, "title" => unit.spec["title"] || unit.id, "title_zh" => unit.spec["title_zh"] }
        end

        result.panels.each { |u| by_ext[u.ext_id]["panels"] << label.call(u) unless u.layer == :builtin }
        result.skills.each { |u| by_ext[u.ext_id]["skills"] << label.call(u) unless u.layer == :builtin }

        out = {}
        result.agents.each do |u|
          next if u.layer == :builtin
          contrib = by_ext[u.ext_id]
          next if contrib["panels"].empty? && contrib["skills"].empty?
          out[u.id] = contrib
        end
        out
      end

      # panel id => list of agent names allowed to see it. Two sources merge:
      #   1. `agent.panels: [id]` — agent-side explicit reference (opt-in mount)
      #   2. `panel.attach: [...]` — panel-author's default suggestion
      #        - `attach: [foo]` → visible to agent `foo`
      #        - `attach: ["*"]` → visible to every known agent
      #        - omitted        → hidden unless (1) references it
      # A panel with no source stays hidden.
      private def panel_agents_map
        result = Hash.new { |h, k| h[k] = [] }
        add = ->(pid, agent) { result[pid] << agent unless result[pid].include?(agent) }

        # Use the cached last_result (populated by the load_all call in
        # container_ext_script_tags which is always called in the same
        # webui_ext_script_tags render pass).  Calling load_all() here with
        # no arguments would overwrite @last_result with a default-layer scan,
        # clobbering any test-injected result and causing panel attach: to
        # silently produce empty lists.
        ext_result = Clacky::ExtensionLoader.last_result

        agent_data = agent_profile_data
        agent_data.each do |name, data|
          ext_id = data["_ext_id"]
          # Base agent panels retain their extension-qualified IDs.
          base_unit = ext_result&.agents&.find { |unit| unit.id == data["base_agent"] }
          Array(base_unit&.spec&.dig("panels")).each do |panel|
            pid = panel.to_s
            add.call(pid.include?("/") ? pid : "#{base_unit.ext_id}/#{pid}", name)
          end
          Array(data["panels"]).each do |panel|
            pid = panel.to_s
            full = pid.include?("/") ? pid : (ext_id ? "#{ext_id}/#{pid}" : pid)
            add.call(full, name)
          end
        end

        # Always include "general" — it is the implicit default profile for sessions
        # that have no custom agent assigned.  Without this, attach: [\"*\"] panels
        # would never appear in general-profile sessions when no named agent dirs exist.
        all_agent_ids = (agent_data.keys + ["general"]).uniq
        Array(ext_result&.panels).each do |unit|
          full_id = "#{unit.ext_id}/#{unit.id}"
          attach = Array(unit.spec["attach"])
          next if attach.empty?
          if attach.include?("*")
            all_agent_ids.each { |a| add.call(full_id, a) }
          else
            all_agent_ids.each do |name|
              add.call(full_id, name) if attach.include?(name) || attach.include?(agent_data.dig(name, "base_agent"))
            end
          end
        end
        result
      end

      # { agent_name => parsed_profile_data } merged across built-in, user, and
      # ext-contributed agents. Override order: ext < user (ext provides defaults
      # for ids not in user dirs; user dirs win on collision).
      private def agent_profile_data
        data = {}
        Array(Clacky::ExtensionLoader.last_result&.agents).each do |unit|
          data[unit.id] = {
            "name"        => unit.id,
            "base_agent"  => unit.spec["base_agent"],
            "description" => unit.spec["description"],
            "panels"      => unit.spec["panels"],
            "skills"      => unit.spec["skills"],
            "_ext_id"     => unit.ext_id,
          }
        end
        agent_profile_dirs.each do |name, dir|
          yml = File.join(dir, "profile.yml")
          next unless File.file?(yml)

          parsed = begin
            YAML.safe_load(File.read(yml)) || {}
          rescue StandardError
            {}
          end
          data[name] = parsed
        end
        data
      end

      # { agent_name => resolved_dir } for user-side agent overrides only.
      # Extension-provided agents are served through the extension pipeline.
      private def agent_profile_dirs
        dirs = {}
        root = Clacky::AgentProfile::USER_AGENTS_DIR
        return dirs unless Dir.exist?(root)

        Dir.children(root).each do |name|
          next if name.start_with?("_")
          full = File.join(root, name)
          next unless File.directory?(full) && File.file?(File.join(full, "profile.yml"))

          dirs[name] = full
        end
        dirs
      end

      # Agent-scoped UI: agents/<name>/webui/**/*.js. Each script is tagged with
      # its owning agent so the client only mounts it for that profile.
      private def agent_webui_script_tags
        agent_profile_dirs.filter_map do |name, dir|
          webui = File.join(dir, "webui")
          next unless Dir.exist?(webui)

          ext_script_block(webui, "/agent_ui/#{name}", id_prefix: "agent/#{name}/", agents: [name])
        end.reject(&:empty?).join("\n")
      end

      # Emit begin/script/end triples for every *.js under `root`, served from
      # `url_base`. `agents`/`panel` carry agent-scoping to _extBegin so the
      # client can decide visibility. Returns "" when the dir is absent.
      private def ext_script_block(root, url_base, id_prefix: "", agents: nil, panel: nil)
        return "" unless Dir.exist?(root)

        Dir.glob(File.join(root, "**", "*.js")).sort.map do |abs|
          rel    = abs.delete_prefix(root + "/")
          ext_id = id_prefix + rel.delete_suffix(".js")
          src    = "#{url_base}/#{rel}"
          # Bracket the extension's own <script> with begin/end markers so that
          # registrations made during its synchronous evaluation are attributed
          # to it (for crash attribution / disable). Synchronous src scripts run
          # in document order, so the surrounding inline scripts run immediately
          # before and after it.
          "<script>Clacky.ext._extBegin(#{ext_id.to_json}, #{agents.to_json}, #{panel.to_json})</script>" \
            "<script src=#{src.to_json} data-ext-id=#{ext_id.to_json}></script>" \
            "<script>Clacky.ext._extEnd()</script>"
        end.join("\n")
      end

      # Whole-program static checks over ext.yml — unknown keys, bad scopes,
      # dangling agent→panel refs, layer-shadow overrides. Uses the already-
      # loaded ExtensionLoader result so this is essentially free at boot.
      private def report_extension_issues
        result = Clacky::ExtensionLoader.load_all
        issues = Clacky::ExtensionVerifier.verify(result)
        return if issues.empty?

        errors = issues.count { |i| i.level == :error }
        warns  = issues.size - errors
        Clacky::Logger.info("[ExtensionVerifier] #{errors} error(s), #{warns} warning(s)")

        issues.each do |issue|
          location = issue.file ? " [#{issue.file}]" : ""
          unit     = issue.unit ? " #{issue.unit}" : ""
          message  = "[ExtensionVerifier] #{issue.ext}#{unit} (#{issue.code}) — #{issue.message}#{location}"
          if issue.level == :error
            Clacky::Logger.error(message)
          else
            Clacky::Logger.warn(message)
          end
        end
      rescue StandardError => e
        Clacky::Logger.warn("[ExtensionVerifier] verify failed: #{e.message}")
      end

      # Serve a file from a resolved extension container: /ext_ui/<ext_id>/<rel>.
      # The container dir is looked up via the loader (it may live in any layer),
      # then strict path containment prevents escaping it. Source files and the
      # icon set are allowed; everything else is refused.
      EXT_UI_TYPES = {
        ".js"   => "application/javascript",
        ".css"  => "text/css",
        ".png"  => "image/png",
        ".jpg"  => "image/jpeg",
        ".jpeg" => "image/jpeg",
        ".webp" => "image/webp",
        ".svg"  => "image/svg+xml",
        ".gif"  => "image/gif",
      }.freeze

      private def serve_ext_ui(req, res)
        rel = req.path.delete_prefix("/ext_ui/")
        ext_id, _, sub = rel.partition("/")

        container = Clacky::ExtensionLoader.load_all.containers[ext_id]
        unless container
          res.status = 404
          res.body   = "not found"
          return
        end

        root = File.expand_path(container[:dir].to_s)
        abs  = File.expand_path(File.join(root, sub))
        unless abs.start_with?(root + File::SEPARATOR) && File.file?(abs)
          res.status = 404
          res.body   = "not found"
          return
        end

        ctype = EXT_UI_TYPES[File.extname(abs).downcase]
        unless ctype
          res.status = 415
          res.body   = "unsupported media type"
          return
        end

        res.status           = 200
        res["Content-Type"]  = ctype
        res["Cache-Control"] = "no-cache"
        res["Pragma"]        = nil
        res.body             = ctype.start_with?("image/") ? File.binread(abs) : File.read(abs)
        compress_response(req, res)
      end

      # Serve agents/<name>/webui/<file> from built-in or user agent dir.
      # Path: /agent_ui/<name>/<rel>. User dir wins on name collision.
      private def serve_agent_ui(req, res)
        rest = req.path.delete_prefix("/agent_ui/")
        name, _, rel = rest.partition("/")
        dir = agent_profile_dirs[name]
        return (res.status = 404; res.body = "not found") unless dir && !rel.empty?

        serve_static_under(req, File.join(dir, "webui"), rel, res)
      end

      # GET /agent_avatar/<id> — serve an agent's avatar image (extension
      # `avatar` file, or a user agent's avatar.png). Read-only, images only.
      private def serve_agent_avatar(req, res)
        id = req.path.delete_prefix("/agent_avatar/").split("/").first.to_s
        return (res.status = 404; res.body = "not found") if id.empty?

        abs = agent_avatar_path(id)
        unless abs && File.file?(abs)
          res.status = 404
          res.body   = "not found"
          return
        end

        ctype = { ".png" => "image/png", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg",
                  ".webp" => "image/webp", ".svg" => "image/svg+xml", ".gif" => "image/gif" }[File.extname(abs).downcase]
        unless ctype
          res.status = 415
          res.body   = "unsupported media type"
          return
        end

        res.status          = 200
        res["Content-Type"] = ctype
        res["Cache-Control"] = "public, max-age=86400"
        res.body            = File.binread(abs)
      end

      private def agent_avatar_path(id)
        unit = Clacky::ExtensionLoader.last_result&.agents&.find { |u| u.id == id }
        avatar_abs = unit&.spec&.[]("avatar_abs").to_s
        return avatar_abs unless avatar_abs.empty?

        user_png = File.expand_path("~/.clacky/agents/#{id}/avatar.png")
        File.file?(user_png) ? user_png : nil
      end

      # Compresses a text response body once per (path, content) pair and
      # replays it from memory. WEBrick's FileHandler never negotiates
      # Content-Encoding, so without this every CSS/JS byte crosses the wire
      # as-is.
      private def compress_response(req, res)
        return unless res.status == 200
        return unless req.request_method == "GET"
        return if res["Content-Encoding"]
        return unless accepts_gzip?(req["Accept-Encoding"])

        body = res.body
        unless body.is_a?(String)
          # FileHandler streams files as an open IO; gzip needs the bytes, so
          # read it, close it, and hand the response a string instead.
          return unless body.respond_to?(:read)

          io   = body
          body = io.read
          io.close if io.respond_to?(:close)
          res.body = body
        end

        type = res["Content-Type"].to_s.split(";").first.to_s.strip.downcase
        return unless COMPRESSIBLE_TYPES.include?(type)
        return if body.bytesize < COMPRESS_MIN_BYTES

        compressed = compress_cached(req.path, body)
        return if compressed.bytesize >= body.bytesize

        res.body                = compressed
        res["Content-Encoding"] = "gzip"
        res["Content-Length"]   = compressed.bytesize.to_s
        res["Vary"]             = "Accept-Encoding"
      end

      private def accepts_gzip?(header)
        return false if header.nil? || header.empty?

        header.split(",").any? do |part|
          coding, *params = part.split(";").map(&:strip)
          next false unless coding.to_s.casecmp("gzip").zero?

          quality = params.find { |p| p.downcase.start_with?("q=") }
          quality.nil? || quality.split("=", 2).last.to_f.positive?
        end
      end

      private def compress_cached(path, body)
        key = "#{path}\0#{body.bytesize}\0#{body.hash}"
        @compressed_bodies_mutex.synchronize do
          hit = @compressed_bodies[key]
          return hit if hit
        end

        compressed = Zlib.gzip(body)
        @compressed_bodies_mutex.synchronize do
          if @compressed_bodies_bytes + compressed.bytesize > COMPRESS_CACHE_LIMIT
            @compressed_bodies.clear
            @compressed_bodies_bytes = 0
          end
          @compressed_bodies[key] = compressed
          @compressed_bodies_bytes += compressed.bytesize
        end
        compressed
      end

      # Read-only static serve of `rel` under `root`, JS/CSS/HTML only, with
      # strict path containment so a crafted rel cannot escape `root`.
      private def serve_static_under(req, root, rel, res)
        root = File.expand_path(root)
        abs  = File.expand_path(File.join(root, rel))
        unless abs.start_with?(root + File::SEPARATOR) && File.file?(abs)
          res.status = 404
          res.body   = "not found"
          return
        end

        ctype = { ".js" => "application/javascript", ".css" => "text/css",
                  ".html" => "text/html; charset=utf-8" }[File.extname(abs)]
        unless ctype
          res.status = 415
          res.body   = "unsupported media type"
          return
        end

        res.status           = 200
        res["Content-Type"]  = ctype
        res["Cache-Control"] = "no-cache"
        res["Pragma"]        = nil
        res.body             = File.read(abs)
        compress_response(req, res)
      end
      def api_browser_status(res)
        json_response(res, 200, @browser_manager.status)
      end

      # POST /api/browser/configure
      # Called by browser-setup skill to write browser.yml and hot-reload the daemon.
      # Body: { chrome_version: "146" }
      def api_browser_configure(req, res)
        body          = JSON.parse(req.body.to_s) rescue {}
        chrome_version = body["chrome_version"].to_s.strip
        return json_response(res, 422, { ok: false, error: "chrome_version is required" }) if chrome_version.empty?

        @browser_manager.configure(chrome_version: chrome_version)
        json_response(res, 200, { ok: true })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/browser/reload
      # Called by browser-setup skill after writing browser.yml.
      # Hot-reloads the MCP daemon with the new configuration.
      def api_browser_reload(res)
        @browser_manager.reload
        json_response(res, 200, { ok: true })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/browser/toggle
      def api_browser_toggle(res)
        enabled = @browser_manager.toggle
        json_response(res, 200, { ok: true, enabled: enabled })
      rescue Clacky::BrowserNotConfiguredError => e
        json_response(res, 409, { ok: false, code: "not_configured", error: e.message })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/browser/settings
      # Body: { screenshot_max_base64_bytes: 300000 }
      # The field is optional — omitting it keeps the current value.
      def api_browser_settings(req, res)
        body = JSON.parse(req.body.to_s) rescue {}

        settings = @browser_manager.update_screenshot_settings(
          max_base64_bytes: body["screenshot_max_base64_bytes"]
        )
        json_response(res, 200, { ok: true }.merge(settings))
      rescue ArgumentError => e
        json_response(res, 422, { ok: false, error: e.message })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/backup/status
      def api_backup_status(res)
        json_response(res, 200, BackupManager.status)
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/backup/run — run a backup immediately.
      def api_backup_run(res)
        result = BackupManager.run!
        json_response(res, 200, { ok: true, archive: File.basename(result[:archive]),
                                  size: result[:size], dest_dir: result[:dest_dir],
                                  status: BackupManager.status })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/backup/download — build a one-off archive and stream it
      # directly to the browser. Not written to dest_dir nor recorded.
      def api_backup_download(res)
        result = BackupManager.build_download!
        res.status                = 200
        res["Content-Type"]       = "application/gzip"
        res["Content-Disposition"] = %(attachment; filename="#{result[:filename]}")
        res["Cache-Control"]      = "no-store"
        res.body                  = File.binread(result[:path])
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      ensure
        FileUtils.rm_f(result[:path]) if result && result[:path]
      end
      # GET /api/backup/progress — packing progress of the archive the
      # download endpoint is currently building. Polled by the settings page.
      def api_backup_progress(res)
        p = BackupManager.progress
        if p
          json_response(res, 200, { packing: true, done: p[:done], total: p[:total] })
        else
          json_response(res, 200, { packing: false })
        end
      end

      # Body: { enabled?, cron?, dest_dir?, keep?, include_sessions? }
      def api_backup_config(req, res)
        body = parse_json_body(req) || {}
        cfg = BackupManager.update_config(
          enabled:          body.key?("enabled") ? body["enabled"] : nil,
          cron:             body["cron"],
          dest_dir:         body.key?("dest_dir") ? body["dest_dir"] : nil,
          keep:             body["keep"],
          include_sessions: body.key?("include_sessions") ? body["include_sessions"] : nil
        )
        json_response(res, 200, { ok: true, config: cfg, status: BackupManager.status })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/telemetry
      # Body: { "event": "share_open" | "share_download", ... }
      # Fire-and-forget telemetry from the WebUI frontend.
      def api_telemetry(req, res)
        body = parse_json_body(req) || {}
        Clacky::Telemetry.share!(event: body["event"], extra: body["extra"])
        json_response(res, 200, { ok: true })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/media/image
      # Body: { "prompt": "...", "aspect_ratio": "landscape|square|portrait",
      #         "output_dir": "<absolute path, optional>" }
      # Routes to the model configured with type=image in agent_config.
      def api_media_image(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        prompt = body["prompt"].to_s
        if prompt.strip.empty?
          return json_response(res, 422, { error: "prompt is required" })
        end

        aspect_ratio = body["aspect_ratio"].to_s
        aspect_ratio = "landscape" if aspect_ratio.empty?
        output_dir   = body["output_dir"].to_s
        output_dir   = @agent_config.default_working_dir || Dir.pwd if output_dir.empty?

        session_id = body["session_id"].to_s
        session_id = nil if session_id.empty?

        result = Clacky::Media::Generator.new(@agent_config).generate_image(
          prompt: prompt,
          aspect_ratio: aspect_ratio,
          output_dir: output_dir,
          image: body["image"],
          images: body["images"],
          resolution: body["resolution"]
        )
        if result["success"]
          log_media_usage(result, prompt: prompt, session_id: session_id)
        end
        status = result["success"] ? 200 : 422
        json_response(res, status, result)
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      def api_media_video(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        prompt = body["prompt"].to_s
        if prompt.strip.empty?
          return json_response(res, 422, { error: "prompt is required" })
        end

        aspect_ratio = body["aspect_ratio"].to_s
        aspect_ratio = "landscape" if aspect_ratio.empty?
        duration     = body["duration_seconds"]
        image        = body["image"]
        output_dir   = body["output_dir"].to_s
        output_dir   = @agent_config.default_working_dir || Dir.pwd if output_dir.empty?

        session_id = body["session_id"].to_s
        session_id = nil if session_id.empty?

        result = Clacky::Media::Generator.new(@agent_config).generate_video(
          prompt: prompt,
          aspect_ratio: aspect_ratio,
          duration_seconds: duration,
          output_dir: output_dir,
          image: image,
          first_frame: body["first_frame"],
          last_frame: body["last_frame"],
          reference_images: body["reference_images"],
          reference_videos: body["reference_videos"],
          reference_audios: body["reference_audios"],
          resolution: body["resolution"],
          generate_audio: body["generate_audio"],
          watermark: body["watermark"],
          seed: body["seed"]
        )
        if result["success"]
          log_media_usage(result, prompt: prompt, session_id: session_id)
        end
        status = result["success"] ? 200 : 422
        json_response(res, status, result)
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      def api_media_video_status(req, res)
        query   = URI.decode_www_form(req.query_string.to_s).to_h
        task_id = query["task_id"].to_s
        if task_id.strip.empty?
          return json_response(res, 422, { error: "task_id is required" })
        end

        output_dir = query["output_dir"].to_s
        output_dir = @agent_config.default_working_dir || Dir.pwd if output_dir.empty?

        result = Clacky::Media::Generator.new(@agent_config).video_status(
          task_id: task_id,
          output_dir: output_dir
        )
        json_response(res, 200, result)
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      def api_media_audio_speech(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        input = body["input"].to_s
        if input.strip.empty?
          return json_response(res, 422, { error: "input is required" })
        end

        voice      = body["voice"]
        output_dir = body["output_dir"].to_s
        output_dir = @agent_config.default_working_dir || Dir.pwd if output_dir.empty?

        session_id = body["session_id"].to_s
        session_id = nil if session_id.empty?

        result = Clacky::Media::Generator.new(@agent_config).generate_speech(
          input: input,
          voice: voice,
          output_dir: output_dir
        )
        if result["success"]
          log_media_usage(result, prompt: input, session_id: session_id)
        end
        status = result["success"] ? 200 : 422
        json_response(res, status, result)
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      def api_media_audio_transcriptions(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        audio_b64 = body["audio_base64"].to_s
        if audio_b64.empty?
          return json_response(res, 422, { error: "audio_base64 is required" })
        end

        mime_type = body["mime_type"].to_s
        mime_type = "audio/webm" if mime_type.empty?

        session_id = body["session_id"].to_s
        session_id = nil if session_id.empty?

        result = Clacky::Media::Generator.new(@agent_config).generate_transcription(
          audio_base64: audio_b64,
          mime_type: mime_type
        )
        if result["success"]
          log_media_usage(result, prompt: nil, session_id: session_id)
        end
        status = result["success"] ? 200 : 422
        json_response(res, status, result)
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      def api_media_video_understand(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        video_b64 = body["video_base64"].to_s
        if video_b64.empty?
          return json_response(res, 422, { error: "video_base64 is required" })
        end

        mime_type = body["mime_type"].to_s
        mime_type = "image/png" if mime_type.empty?

        prompt = body["prompt"].to_s

        result = Clacky::Media::Generator.new(@agent_config).understand_video(
          video_base64: video_b64,
          mime_type: mime_type,
          prompt: prompt
        )
        if result["success"]
          Clacky::Logger.info("[Media] video_understanding generated model=#{result["model"]} provider=#{result["provider"]} cost_usd=#{result["cost_usd"].to_f}")
        end
        status = result["success"] ? 200 : 422
        json_response(res, status, result)
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      private def log_media_usage(result, prompt:, session_id: nil)
        require_relative "../billing/media_usage"
        Clacky::Billing::MediaUsage.record(result, prompt: prompt, session_id: session_id)
      end

      # GET /api/media/types
      # Returns which media types are configured in agent_config.models.
      # Used by the media-gen skill to decide whether to surface generation
      # capabilities to the user.
      def api_media_types(res)
        out = {}
        Clacky::Providers::MEDIA_KINDS.each do |t|
          state = @agent_config.media_state(t)
          out[t] =
            if state["configured"]
              {
                configured: true,
                model:      state["model"],
                base_url:   state["base_url"],
                source:     state["source"]
              }
            else
              { configured: false, source: "off" }
            end
        end
        json_response(res, 200, out)
      end

      # GET /api/config/media
      # Used by the Settings UI to render the tri-state media controls.
      # Per-kind payload mirrors AgentConfig#media_state.
      def api_get_media_config(res)
        out = {}
        Clacky::Providers::MEDIA_KINDS.each do |t|
          state = @agent_config.media_state(t)
          entry = @agent_config.find_model_by_type(t)
          out[t] = {
            source:     state["source"],
            model:      state["model"],
            base_url:   state["base_url"],
            api_key_masked: entry ? mask_api_key(entry["api_key"]) : nil,
            provider:   state["provider"],
            available:  state["available"],
            aliases:    state["aliases"] || {},
            primary:    state["primary"] || false,
            stale:      state["stale"] || false,
            requested_model: state["requested_model"],
            configured: state["configured"]
          }
          if entry && entry["base_url"] && state["source"] != "custom"
            out[t][:saved_custom] = { model: entry["model"], base_url: entry["base_url"] }
          end
        end

        # Surface what the current default model can offer, even when the
        # user is currently in "off" — the UI uses this to render the
        # auto-mode preview ("Auto would use X").
        default = @agent_config.find_model_by_type("default")
        provider_id = default && @agent_config.provider_id_for(default)
        defaults = {}
        Clacky::Providers::MEDIA_KINDS.each do |t|
          defaults[t] = {
            provider:  provider_id,
            model:     provider_id ? Clacky::Providers.default_media_model(provider_id, t) : nil,
            available: provider_id ? Clacky::Providers.media_models(provider_id, t) : [],
            aliases:   provider_id ? Clacky::Providers.media_model_aliases(provider_id, t) : {}
          }
        end

        json_response(res, 200, { media: out, default_provider: defaults })
      end

      # PATCH /api/config/media/:kind
      # Body: { source: "off"|"auto"|"custom", model?, base_url?, api_key?,
      #         anthropic_format? }
      # off / auto — remove any custom entry; "auto" lets the virtual
      # derivation in AgentConfig#find_model_by_type take over.
      # custom — replace any existing custom entry with the supplied fields.
      # POST /api/config/media/test
      # Body: { kind, source, model, base_url, api_key }
      # Lightweight preflight: GET <base_url>/models to verify connectivity,
      # auth, and that the requested model is exposed by the endpoint.
      # No image is generated — zero cost, sub-second.
      def api_test_media_config(req, res)
        body = parse_json_body(req) || {}
        kind = body["kind"].to_s
        return json_response(res, 422, { code: "invalid_kind" }) unless %w[image video audio].include?(kind)
        return json_response(res, 422, { code: "only_image_kind_supported" }) unless kind == "image"

        api_key = body["api_key"].to_s
        if api_key.empty? || api_key.include?("****")
          existing = @agent_config.find_model_by_type(kind) || {}
          api_key = existing["api_key"].to_s
        end

        model    = body["model"].to_s.strip
        base_url = body["base_url"].to_s.strip

        if model.empty? || base_url.empty? || api_key.empty?
          return json_response(res, 200, { ok: false, code: "missing_fields" })
        end

        result = preflight_media_endpoint(base_url: base_url, api_key: api_key, model: model)
        json_response(res, 200, result)
      rescue => e
        json_response(res, 200, { ok: false, code: "unexpected_error", params: { message: e.message } })
      end

      private def preflight_media_endpoint(base_url:, api_key:, model:)
        fetch = Clacky::Server::ModelsClient.model_ids(base_url: base_url, api_key: api_key)
        unless fetch[:ok]
          return { ok: false, code: fetch[:code], params: fetch[:params] }
        end

        ids = fetch[:ids]
        if ids.empty?
          return { ok: true, code: "model_unverified" }
        end

        if ids.include?(model)
          { ok: true, code: "model_available", params: { model: model } }
        else
          { ok: false, code: "model_not_found", params: { model: model } }
        end
      end

      def api_update_media_config(kind, req, res)
        update_sidecar_config(res, kind, parse_json_body(req) || {})
      end

      private def update_sidecar_config(res, kind, body)
        source = body["source"].to_s
        unless %w[off auto custom].include?(source)
          return json_response(res, 422, { error: "invalid source" })
        end

        existing = @agent_config.models.find { |m| m["type"] == kind }

        case source
        when "off"
          if existing
            existing["mode"] = "off"
          else
            @agent_config.models << {
              "id"   => SecureRandom.uuid,
              "type" => kind,
              "mode" => "off"
            }
          end
        when "auto"
          override = body["model"].to_s.strip
          if existing
            existing.delete("disabled")
            existing["mode"] = "auto"
            if override.empty?
              # empty model on "auto" means "revert to the provider default"
              existing.delete("model")
            else
              existing["model"] = override
            end
          else
            unless override.empty?
              @agent_config.models << {
                "id"    => SecureRandom.uuid,
                "type"  => kind,
                "mode"  => "auto",
                "model" => override
              }
            end
          end
        when "custom"
          model    = body["model"].to_s.strip
          base_url = body["base_url"].to_s.strip
          api_key  = body["api_key"].to_s
          if api_key.empty? || api_key.include?("****")
            api_key = existing ? existing["api_key"].to_s : ""
          end
          if model.empty? || base_url.empty? || api_key.empty?
            return json_response(res, 422, { error: "model, base_url, api_key are required" })
          end

          if existing
            existing["model"]            = model
            existing["base_url"]         = base_url
            existing["api_key"]          = api_key
            existing["anthropic_format"] = body["anthropic_format"] || false
            existing["mode"]             = "custom"
            existing.delete("disabled")
          else
            @agent_config.models << {
              "id"               => SecureRandom.uuid,
              "model"            => model,
              "base_url"         => base_url,
              "api_key"          => api_key,
              "anthropic_format" => body["anthropic_format"] || false,
              "type"             => kind,
              "mode"             => "custom"
            }
          end
        end

        @agent_config.save
        state = kind == "ocr" ? @agent_config.ocr_state : @agent_config.media_state(kind)
        json_response(res, 200, { ok: true, state: state })
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      # GET /api/config/ocr
      # Returns the OCR sidecar state for the Settings UI. Mirrors media_state
      # in shape so the UI can render OCR with the same row component.
      def api_get_ocr_config(res)
        state = @agent_config.ocr_state
        entry = @agent_config.find_model_by_type("ocr")

        out = {
          source:         state["source"],
          model:          state["model"],
          base_url:       state["base_url"],
          api_key_masked: entry ? mask_api_key(entry["api_key"]) : nil,
          provider:       state["provider"],
          available:      state["available"],
          stale:          state["stale"] || false,
          requested_model: state["requested_model"],
          configured:     state["configured"],
          primary:        state["primary"] || false
        }
        if entry && entry["base_url"] && state["source"] != "custom"
          out[:saved_custom] = { model: entry["model"], base_url: entry["base_url"] }
        end

        # Auto-mode preview: surface what the OCR sidecar *would* be if the
        # user flipped to "auto" — derived from the same provider as the
        # current default model.
        default = @agent_config.find_model_by_type("default")
        provider_id = default && @agent_config.provider_id_for(default)
        default_preview = {
          provider:  provider_id,
          model:     provider_id ? Clacky::Providers.default_ocr_model(provider_id) : nil,
          available: provider_id ? Clacky::Providers.ocr_models(provider_id) : []
        }

        json_response(res, 200, { ocr: out, default_provider: default_preview })
      end

      # PATCH /api/config/ocr
      # Body: { source: "off"|"auto"|"custom", model?, base_url?, api_key?,
      #         anthropic_format? }
      def api_update_ocr_config(req, res)
        update_sidecar_config(res, "ocr", parse_json_body(req) || {})
      end

      # POST /api/config/ocr/test
      # Reuses the media preflight (GET /models) — same connectivity check.
      def api_test_ocr_config(req, res)
        body = parse_json_body(req) || {}
        api_key = body["api_key"].to_s
        if api_key.empty? || api_key.include?("****")
          existing = @agent_config.find_model_by_type("ocr") || {}
          api_key = existing["api_key"].to_s
        end

        model    = body["model"].to_s.strip
        base_url = body["base_url"].to_s.strip

        if model.empty? || base_url.empty? || api_key.empty?
          return json_response(res, 200, { ok: false, code: "missing_fields" })
        end

        result = preflight_media_endpoint(base_url: base_url, api_key: api_key, model: model)
        json_response(res, 200, result)
      rescue => e
        json_response(res, 200, { ok: false, code: "unexpected_error", params: { message: e.message } })
      end

      # GET /api/config/search
      # Lists installed searchers so the UI can offer whatever the user dropped
      # into ~/.clacky/searchers/, not just the bundled ones.
      def api_get_search_config(res)
        config = Clacky::SearchConfig.load
        json_response(res, 200, {
          ok: true,
          provider: config["provider"],
          keys_masked: masked_search_keys(config),
          available: Clacky::Utils::SearcherManager.available
        })
      end

      # PATCH /api/config/search
      # Body: { provider?: "tavily"|"deepseek_web"|"", key?: "..." }
      # Omitted fields keep their current value.
      def api_update_search_config(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        provider = body["provider"].to_s.strip
        if body.key?("provider") && !search_provider_known?(provider)
          return json_response(res, 422, { error: "Unknown search provider: #{provider}" })
        end

        current = Clacky::SearchConfig.load
        final_provider = body.key?("provider") ? provider : current["provider"]
        # A masked value only ever stands for the same provider's stored key.
        key = body["key"].to_s
        key = Clacky::SearchConfig.key_for(final_provider) if key.include?("****")
        final_key = body.key?("key") ? key : Clacky::SearchConfig.key_for(final_provider)

        # deepseek_web falls back to the configured model key, so it may be
        # saved without one. Every other searcher is a script that reads the
        # key from CLACKY_SEARCH_KEY and cannot run without it.
        if !final_provider.empty? &&
           final_provider != Clacky::SearchConfig::DEEPSEEK_WEB &&
           final_key.to_s.strip.empty?
          return json_response(res, 422, {
            error: "API key is required for search provider '#{final_provider}'"
          })
        end

        Clacky::SearchConfig.save(
          provider: body.key?("provider") ? provider : nil,
          key: body.key?("key") ? key : nil
        )
        config = Clacky::SearchConfig.load
        json_response(res, 200, { ok: true, provider: config["provider"], keys_masked: masked_search_keys(config) })
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      private def masked_search_keys(config)
        config["keys"].transform_values { |key| mask_api_key(key) }
      end

      private def search_provider_known?(provider)
        return true if provider.empty?
        return true if provider == Clacky::SearchConfig::DEEPSEEK_WEB

        !Clacky::Utils::SearcherManager.path_for(provider).nil?
      end

      # POST /api/config/search/test
      # Runs the configured engine with a fixed query so the user gets a
      # definitive answer before saving, rather than discovering a bad key mid-task.
      def api_test_search_config(req, res)
        body = parse_json_body(req) || {}
        provider = body["provider"].to_s.strip
        return json_response(res, 200, { ok: false, message: "provider is required" }) if provider.empty?

        key = body["key"].to_s
        key = Clacky::SearchConfig.key_for(provider) if key.empty? || key.include?("****")
        return test_deepseek_web_search(res, key) if provider == Clacky::SearchConfig::DEEPSEEK_WEB

        script = Clacky::Utils::SearcherManager.path_for(provider)
        return json_response(res, 200, { ok: false, message: "searcher not found: #{provider}" }) unless script

        stdout, stderr, status = Clacky::Utils::ParserManager.capture3_with_timeout(
          { "CLACKY_SEARCH_KEY" => key },
          Clacky::Utils::SearcherManager.interpreter_for(script),
          script, "openclacky", "1",
          timeout: 30
        )

        if status == :timeout
          return json_response(res, 200, { ok: false, message: "searcher timed out" })
        end

        unless status.success?
          message = stderr.to_s.strip
          return json_response(res, 200, { ok: false, message: message.empty? ? "searcher failed" : message })
        end

        count = begin
          JSON.parse(stdout.to_s).size
        rescue StandardError
          return json_response(res, 200, { ok: false, message: "searcher did not output a JSON array" })
        end

        json_response(res, 200, { ok: true, message: "Returned #{count} result(s)" })
      rescue => e
        json_response(res, 200, { ok: false, message: e.message })
      end

      private def test_deepseek_web_search(res, key)
        key = @agent_config.deepseek_web_key.to_s if key.empty?
        if key.empty?
          return json_response(res, 200, {
            ok: false, message: "No DeepSeek key: fill one in or configure a DeepSeek / OpenClacky model"
          })
        end

        results = Clacky::DeepSeekWebTools.search(
          query: "openclacky", count: 1, api_key: key,
          base_url: @agent_config.deepseek_web_base_url(key)
        )
        json_response(res, 200, { ok: true, message: "Returned #{results.size} result(s)" })
      rescue => e
        json_response(res, 200, { ok: false, message: e.message })
      end

      # POST /api/internal/ocr-image
      # Internal endpoint used by parser scripts (e.g. pdf_parser_vlm.py) to
      # transcribe a single image via the configured OCR sidecar. Localhost-
      # only by virtue of the standard auth path: when the server binds to
      # 127.0.0.1 (@localhost_only), check_access_key returns true without
      # requiring a token, so parsers running on the same host can call this
      # endpoint with no extra wiring.
      #
      # Request:  multipart/form-data with field "image" (binary), optional "prompt"
      #           OR JSON body { "data_url": "data:image/png;base64,...", "prompt": "..." }
      # Response: { ok: true, text: "..." } or { ok: false, message: "..." }
      def api_internal_ocr_image(req, res)
        entry = @agent_config.find_model_by_type("ocr")
        unless entry
          return json_response(res, 503, { ok: false, message: "OCR sidecar not configured" })
        end

        prompt   = nil
        data_url = nil
        bytes    = nil
        mime     = "image/png"

        ctype = req.content_type.to_s
        if ctype.start_with?("multipart/form-data")
          parts = req.query
          if (img = parts["image"])
            bytes = img.respond_to?(:read) ? img.read : img.to_s
            mime  = (img.respond_to?(:[]) ? img["content-type"].to_s : nil)
            mime  = "image/png" if mime.nil? || mime.empty?
          end
          prompt = parts["prompt"].to_s if parts["prompt"]
        else
          body = parse_json_body(req) || {}
          data_url = body["data_url"].to_s
          prompt   = body["prompt"].to_s if body["prompt"]
        end

        image =
          if bytes && !bytes.empty?
            { bytes: bytes, mime_type: mime }
          elsif data_url && !data_url.empty?
            { data_url: data_url }
          else
            return json_response(res, 400, { ok: false, message: "image or data_url required" })
          end

        text = Clacky::Vision::Resolver.new(entry).describe(image, prompt: prompt)
        if text && !text.strip.empty?
          json_response(res, 200, { ok: true, text: text })
        else
          json_response(res, 200, { ok: false, message: "OCR returned empty result" })
        end
      rescue => e
        json_response(res, 500, { ok: false, message: e.message })
      end

      # POST /api/onboard/complete
      # Called after key setup is done (soul_setup is optional/skipped).
      # Creates the default session if none exists yet, returns it.
      def api_onboard_complete(req, res)
        create_default_session if @registry.list(limit: 1).empty?
        first_session = @registry.list(limit: 1).first
        json_response(res, 200, { ok: true, session: first_session })
      end

      # POST /api/onboard/skip-soul
      # Writes a minimal SOUL.md so the soul_setup phase is not re-triggered
      # on the next server start when the user chooses to skip the conversation.
      def api_onboard_skip_soul(req, res)
        body = parse_json_body(req)
        lang = Clacky::I18n.normalize(body["lang"]) || Clacky::I18n.env_locale
        soul_content = lang == "zh" ? DEFAULT_SOUL_MD_ZH : DEFAULT_SOUL_MD

        agents_dir = File.expand_path("~/.clacky/agents")
        FileUtils.mkdir_p(agents_dir)
        soul_path = File.join(agents_dir, "SOUL.md")
        unless File.exist?(soul_path)
          File.write(soul_path, soul_content)
        end
        json_response(res, 200, { ok: true })
      end

      # ── Brand API ─────────────────────────────────────────────────────────────

      # Process-wide mutex guarding heartbeat trigger state.
      # Used by #trigger_async_heartbeat! to ensure only one heartbeat Thread is
      # in flight at a time, no matter how many concurrent /api/brand/status
      # requests arrive from the Web UI poller.
      BRAND_HEARTBEAT_MUTEX   = Mutex.new
      # Tracks whether a heartbeat Thread is currently running.
      @@brand_heartbeat_inflight = false

      # Mutex + inflight flag for async distribution refresh. Mirrors the
      # heartbeat pattern above so the same guarantees hold: at most one
      # refresh thread per process regardless of how many concurrent
      # /api/brand/status polls arrive from the Web UI.
      BRAND_DIST_REFRESH_MUTEX   = Mutex.new
      @@brand_dist_refresh_inflight = false

      # Fire a heartbeat in a background Thread without blocking the caller.
      #
      # Contract:
      #   * Only one heartbeat Thread may be running at any moment across the
      #     whole process. If one is already in flight, this call is a no-op.
      #   * The caller never waits: it returns immediately after (at most)
      #     spawning the Thread.
      #   * The Thread rescues everything so a network failure cannot kill the
      #     server or leak an exception through the web stack.
      def trigger_async_heartbeat!
        BRAND_HEARTBEAT_MUTEX.synchronize do
          if @@brand_heartbeat_inflight
            Clacky::Logger.debug("[Brand] heartbeat already in flight, skipping")
            return
          end
          @@brand_heartbeat_inflight = true
        end

        Clacky::ThreadRegistry.spawn(name: "brand-heartbeat") do
          Clacky::Logger.info("[Brand] async heartbeat starting...")
          begin
            brand  = Clacky::BrandConfig.load
            result = brand.heartbeat!
            if result[:success]
              Clacky::Logger.info("[Brand] async heartbeat OK")
            else
              Clacky::Logger.warn("[Brand] async heartbeat failed — #{result[:message]}")
            end
          rescue StandardError => e
            Clacky::Logger.warn("[Brand] async heartbeat raised: #{e.class}: #{e.message}")
          ensure
            BRAND_HEARTBEAT_MUTEX.synchronize do
              @@brand_heartbeat_inflight = false
            end
          end
        end
      end

      # Fire a public-distribution refresh in a background Thread.
      #
      # Used for installs that have a package_name configured via install.sh
      # but haven't activated a license yet — they would otherwise never see
      # the brand logo / theme / homepage_url until activation. See
      # BrandConfig#refresh_distribution! for the end-to-end flow.
      #
      # Contract mirrors #trigger_async_heartbeat!:
      #   * At most one refresh Thread in flight process-wide.
      #   * Caller never waits — Web UI first paint is not blocked on network.
      #   * All exceptions are swallowed; a refresh failure must not crash the
      #     server or leak through the web stack.
      def trigger_async_distribution_refresh!
        refresh_source = worker_clacky_license_server
        source_current = -> { effective_clacky_license_server == refresh_source }
        unless source_current.call
          Clacky::Logger.debug("[Brand] distribution refresh skipped — worker source is stale")
          return
        end

        BRAND_DIST_REFRESH_MUTEX.synchronize do
          if @@brand_dist_refresh_inflight
            Clacky::Logger.debug("[Brand] distribution refresh already in flight, skipping")
            return
          end
          @@brand_dist_refresh_inflight = true
        end

        Clacky::ThreadRegistry.spawn(name: "brand-dist-refresh") do
          Clacky::Logger.info("[Brand] async distribution refresh starting...")
          begin
            brand  = Clacky::BrandConfig.load
            result = brand.refresh_distribution!(&source_current)
            if result[:success]
              Clacky::Logger.info("[Brand] async distribution refresh OK")
            else
              Clacky::Logger.debug("[Brand] async distribution refresh skipped/failed — #{result[:message]}")
            end
            # Brand skills are installed on demand from the skills panel — no
            # background sync here.
          rescue StandardError => e
            Clacky::Logger.warn("[Brand] async distribution refresh raised: #{e.class}: #{e.message}")
          ensure
            BRAND_DIST_REFRESH_MUTEX.synchronize do
              @@brand_dist_refresh_inflight = false
            end
          end
        end
      end

      # GET /api/brand/status
      # Returns whether brand activation is needed.
      # Mirrors the onboard/status pattern so the frontend can gate on it.
      #
      # Response:
      #   { branded: false }                              → no brand, nothing to do
      #   { branded: true, needs_activation: true,
      #     product_name: "JohnAI" }                     → license key required
      #   { branded: true, needs_activation: false,
      #     product_name: "JohnAI", warning: "..." }     → activated, possible warning
      def api_brand_status(res)
        brand = Clacky::BrandConfig.load

        unless brand.branded?
          refresh_pending = false
          if brand.distribution_refresh_due?
            trigger_async_distribution_refresh!
            refresh_pending = true
          end

          json_response(res, 200, {
            branded: false,
            distribution_refresh_pending: refresh_pending
          })
          return
        end

        unless brand.activated?
          # Refresh public brand assets (logo, theme, homepage_url, support_*)
          # if due. This catches the common case of `install.sh --brand-name=X`
          # which writes only product_name + package_name — without this poll
          # the user would never see the brand's logo/theme until activation.
          # Completely asynchronous: we do NOT wait for the network round-trip.
          #
          # `distribution_refresh_pending` lets the Web UI know a refresh is
          # in flight, so it can re-poll /api/brand shortly and apply the
          # logo/theme without requiring the user to activate or refresh the
          # page first.
          refresh_pending = false
          if brand.distribution_refresh_due?
            trigger_async_distribution_refresh!
            refresh_pending = true
          end

          json_response(res, 200, {
            branded:                       true,
            needs_activation:              true,
            product_name:                  brand.product_name,
            homepage_url:                  brand.homepage_url,
            logo_url:                      brand.logo_url,
            theme_color:                   brand.theme_color,
            test_mode:                     @brand_test,
            distribution_refresh_pending:  refresh_pending
          })
          return
        end

        # Send heartbeat asynchronously if interval has elapsed (once per day).
        #
        # We must NOT block this HTTP response on the heartbeat call: a slow or
        # unreachable license server would otherwise stall the Web UI's first
        # paint for up to ~92s (2 hosts × 2 attempts × 23s timeout). The fresh
        # expires_at / last_heartbeat will be picked up on the next /api/brand/status
        # poll, which is sufficient for a once-per-day check.
        if brand.heartbeat_due?
          trigger_async_heartbeat!
        else
          Clacky::Logger.debug("[Brand] api_brand_status: heartbeat not due yet")
        end

        Clacky::Logger.debug("[Brand] api_brand_status: expired=#{brand.expired?} grace_exceeded=#{brand.grace_period_exceeded?} expires_at=#{brand.license_expires_at&.iso8601 || "nil"}")

        warning      = nil
        warning_type = nil
        if brand.expired?
          warning      = "Your #{brand.product_name} license has expired. Please renew to continue."
          warning_type = "expired"
        elsif brand.grace_period_exceeded?
          warning      = "License server unreachable for more than 3 days. Please check your connection."
          warning_type = "unreachable"
        elsif brand.license_expires_at && !brand.expired?
          days_remaining = ((brand.license_expires_at - Time.now.utc) / 86_400).ceil
          if days_remaining <= 7
            warning      = "Your #{brand.product_name} license expires in #{days_remaining} day#{"s" if days_remaining != 1}. Please renew soon."
            warning_type = "expiring"
          end
        end

        Clacky::Logger.debug("[Brand] api_brand_status: warning=#{warning.inspect} warning_type=#{warning_type.inspect}")

        json_response(res, 200, {
          branded:          true,
          needs_activation: false,
          product_name:     brand.product_name,
          homepage_url:     brand.homepage_url,
          logo_url:         brand.logo_url,
          warning:          warning,
          warning_type:     warning_type,
          test_mode:        @brand_test,
          user_licensed:    brand.user_licensed?,
          license_user_id:  brand.license_user_id
        })
      end

      # POST /api/brand/activate
      # Body: { license_key: "XXXX-XXXX-XXXX-XXXX-XXXX" }
      # Activates the license and persists the result to brand.yml.
      def api_brand_activate(req, res)
        body = parse_json_body(req)
        key  = body["license_key"].to_s.strip

        if key.empty?
          json_response(res, 422, { ok: false, error: "license_key is required" })
          return
        end

        brand  = Clacky::BrandConfig.load
        result = @brand_test ? brand.activate_mock!(key) : brand.activate!(key)

        if result[:success]
          # Refresh skill_loader so brand skills installed from the panel become
          # loadable. Installation itself is user-driven.
          @skill_loader = Clacky::SkillLoader.new(working_dir: nil, brand_config: brand)
          json_response(res, 200, {
            ok:            true,
            product_name:  result[:product_name] || brand.product_name,
            user_id:       result[:user_id] || brand.license_user_id,
            user_licensed: brand.user_licensed?,
            theme_color:   brand.theme_color
          })
        else
          json_response(res, 422, { ok: false, error: result[:message] })
        end
      end

      # DELETE /api/brand/license
      # Deactivates (unbinds) the current brand license and clears all brand state.
      # Brand skills are removed from disk. Returns 200 on success.
      private def api_brand_deactivate(res)
        deactivate_brand!
        json_response(res, 200, { ok: true })
      end

      private def deactivate_brand!
        Clacky::BrandConfig.load.deactivate!
        @skill_loader = Clacky::SkillLoader.new(
          working_dir: nil,
          brand_config: Clacky::BrandConfig.new({})
        )
      end

      # GET /api/brand/skills
      # Fetches the brand skills list from the cloud, enriched with local installed version.
      # Returns 200 with skill list, or 403 when license is not activated.
      # If the remote API call fails, falls back to locally installed skills with a warning.
      # GET /api/store/skills
      # Returns the public skill store catalog from the OpenClacky Cloud API.
      # Requires an activated license — uses HMAC auth with scope: "store" to fetch
      # platform-wide published public skills (not filtered by the user's own skills).
      # Falls back to the hardcoded catalog when license is not activated or API is unavailable.
      def api_store_skills(res)
        brand  = Clacky::BrandConfig.load
        result = brand.fetch_store_skills!

        if result[:success]
          json_response(res, 200, { ok: true, skills: result[:skills] })
        else
          # License not activated or remote API unavailable — return empty list
          json_response(res, 200, {
            ok:      true,
            skills:  [],
            warning: result[:error] || "Could not reach the skill store."
          })
        end
      end

      # GET /api/store/extensions?q=&sort=
      #
      # Public extension marketplace catalog — always returns the full public
      # catalog regardless of brand status. Both brand and non-brand users see
      # the same public marketplace here.
      def api_store_extensions(req, res)
        brand  = Clacky::BrandConfig.load
        result = brand.search_extensions!(query: req.query["q"], sort: req.query["sort"], page: req.query["page"], per_page: req.query["per_page"])

        if result[:success]
          installed = installed_extension_containers
          extensions = Array(result[:extensions]).map do |ext|
            slug      = ext["name"] || ext[:name] || ext["slug"] || ext[:slug]
            container = installed[slug]
            ext.merge(
              # `id` on a catalog entry is the store's own row id; local
              # operations (uninstall) need the installed directory name.
              "slug"              => slug,
              "installed"         => !container.nil?,
              "installed_version" => container&.dig(:version),
              # A catalog row still shows the "disabled" badge: switching an
              # extension off does not remove it from the marketplace, and the
              # row's "+" (enable) affordance is driven by this flag.
              "disabled"          => container ? container[:disabled] == true : false
            )
          end
          json_response(res, 200, { ok: true, extensions: extensions, meta: result[:meta] })
        else
          json_response(res, 200, {
            ok:         true,
            extensions: [],
            warning:    result[:error] || "Could not reach the extension store."
          })
        end
      end

      # GET /api/store/extensions/brand
      #
      # Brand-private extension catalog — only available to users with an
      # activated brand license. Returns extensions belonging to this brand via
      # BrandConfig#fetch_brand_extensions!.
      # Returns 403 when the license is not activated.
      def api_store_extensions_brand(req, res)
        brand = Clacky::BrandConfig.load

        unless brand.activated?
          json_response(res, 403, { ok: false, error: "Brand license not activated." })
          return
        end

        sort = req.query["sort"].to_s
        sort = "downloads" unless %w[downloads newest updated].include?(sort)
        result = brand.fetch_brand_extensions!(sort: sort)

        if result[:success]
          installed = installed_extension_containers
          extensions = Array(result[:extensions]).map do |ext|
            slug      = ext["name"] || ext[:name] || ext["slug"] || ext[:slug]
            container = installed[slug]
            # Merge local container data (e.g. emoji) for self-authored extensions.
            local_overrides = {}
            if container && ext["emoji"].to_s.empty?
              local_emoji = container.dig(:raw, "emoji") || container[:emoji]
              local_overrides["emoji"] = local_emoji if local_emoji.to_s.strip != ""
            end
            ext.merge(
              # Same as the public catalog: `id` is the store's row id, while
              # uninstall/enable need the slug the extension was installed as.
              # Installed state comes from the local disk scan — the platform's
              # own record lags behind a fresh install, which left freshly
              # installed brand extensions still showing the install button.
              "slug"              => slug,
              "installed"         => !container.nil?,
              "installed_version" => container&.dig(:version) || ext["installed_version"],
              "disabled"          => container ? container[:disabled] == true : false,
              **local_overrides
            )
          end
          json_response(res, 200, { ok: true, extensions: extensions })
        else
          json_response(res, 200, {
            ok:         true,
            extensions: [],
            warning:    result[:error] || "Could not reach the extension store."
          })
        end
      end

      # GET /api/store/extensions/system
      #
      # Returns only the builtin (system) extensions shipped with the gem.
      def api_store_extensions_system(res)
        result   = Clacky::ExtensionLoader.load_all

        hidden = %w[coding general ext-studio].to_set

        extensions = Array(result&.containers).filter_map do |ext_id, container|
          next unless container[:layer] == :builtin
          next if hidden.include?(ext_id)

          local_name   = container[:name].to_s.then { |n| n.empty? ? ext_id : n }
          local_desc   = container.dig(:raw, "description").to_s
          local_desc_zh = container.dig(:raw, "description_zh").to_s
          local_author = container[:author].to_s
          local_units  = units_from_container(container)
          {
            "id"              => ext_id,
            "name"            => local_name,
            "display_name"    => container.dig(:raw, "display_name") || local_name,
            "display_name_zh" => container.dig(:raw, "display_name_zh"),
            "slug"            => ext_id,
            "version"         => container[:version],
            "description"     => local_desc,
            "description_zh"  => local_desc_zh,
            "author"          => local_author,
            "icon_url"        => extension_icon_url(container),
            "units"           => local_units,
            "layer"           => "builtin",
            "installed"       => true,
            "removable"       => false,
            "disabled"        => container[:disabled] == true,
          }
        end

        json_response(res, 200, { ok: true, extensions: extensions })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/store/extensions/installed
      #
      # Every extension that lives on this machine, regardless of whether it is
      # still listed on the marketplace, ordered builtin → installed: builtin is
      # official (ships with the gem, can only be switched off), installed came
      # from the marketplace via the user and can be removed. Extensions that own
      # a dedicated surface (coding, general, ext-studio) are hidden here too —
      # they are not user-managed extensions.
      def api_store_extensions_installed(res)
        hidden  = %w[coding general ext-studio].to_set
        result  = Clacky::ExtensionLoader.load_all
        layers  = Clacky::ExtensionLoader::LAYERS

        entries = Array(result&.containers).select do |ext_id, container|
          next false unless %i[builtin installed].include?(container[:layer])
          next false if container[:layer] == :builtin && hidden.include?(ext_id)

          true
        end.sort_by { |ext_id, container| [layers.index(container[:layer]) || 99, ext_id] }

        market_by_slug = fetch_batch_market_data(entries.map { |ext_id, _c| ext_id })

        extensions = entries.map do |ext_id, container|
          builtin = container[:layer] == :builtin
          market  = market_by_slug[ext_id]
          # A builtin extension's manifest is the source of truth for its text: it
          # ships with the gem, and plenty of builtins were never published, so a
          # marketplace miss must not paint them as delisted.
          label = builtin ? nil : market
          local_name = container[:name].to_s.then { |n| n.empty? ? ext_id : n }
          {
            "id"                => ext_id,
            "name"              => label ? (label["name"] || ext_id) : local_name,
            "display_name"      => (label && label["display_name"]) || container.dig(:raw, "display_name") || local_name,
            "display_name_zh"   => (label && label["display_name_zh"]) || container.dig(:raw, "display_name_zh"),
            "name_zh"           => label&.dig("name_zh"),
            "name_en"           => label&.dig("name_en"),
            "slug"              => ext_id,
            "version"           => (label && label["version"]) || container[:version],
            "installed_version" => container[:version],
            "description"       => (label && label["description"]) || container.dig(:raw, "description").to_s,
            "description_zh"    => (label && label["description_zh"]) || container.dig(:raw, "description_zh").to_s,
            "author"            => (label && label["author"]) || container[:author].to_s,
            "icon_url"          => builtin ? extension_icon_url(container) : (market&.dig("icon_url") || extension_icon_url(container)),
            "units"             => (label && label["units"]) || units_from_container(container),
            "homepage"          => (label && label["homepage"]) || container[:homepage].to_s,
            "origin"            => (label && (label["origin"] || container[:origin])) || container[:origin],
            "hub_active"        => market&.dig("hub_active"),
            "download_count"    => market&.dig("download_count").to_i,
            # Unlisted means the marketplace lost track of it: either the batch
            # lookup came back empty, or the platform flagged it unlisted:true
            # (brand-private extension pulled from distribution, not yet deleted).
            "unlisted"          => !builtin && (market.nil? || market["unlisted"] == true),
            "layer"             => container[:layer].to_s,
            "installed"         => true,
            "removable"         => container[:layer] == :installed,
            "disabled"          => container[:disabled] == true,
          }
        end

        json_response(res, 200, { ok: true, extensions: extensions })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/store/extensions/local
      #
      # The extensions the user develops on this machine (the "local" layer under
      # ~/.clacky/ext/local). They are never part of the marketplace catalog nor
      # of the installed list, so the personal-creation tab reads them here.
      # Disabled containers stay in the list on purpose: switching one back on is
      # the main reason to open this tab.
      def api_store_extensions_local(res)
        result  = Clacky::ExtensionLoader.load_all
        entries = Array(result&.containers).select do |_ext_id, container|
          container[:layer] == :local
        end

        # Most recently edited first: this tab is a workbench, not a catalog.
        ordered = entries.sort_by { |_ext_id, container| -local_extension_mtime(container) }

        extensions = ordered.map do |ext_id, container|
          local_name = container[:name].to_s
          local_name = ext_id if local_name.empty?
          {
            "id"              => ext_id,
            "name"            => local_name,
            "display_name"    => container.dig(:raw, "display_name") || local_name,
            "display_name_zh" => container.dig(:raw, "display_name_zh"),
            "description"     => container.dig(:raw, "description").to_s,
            "description_zh"  => container.dig(:raw, "description_zh").to_s,
            "version"         => container[:version],
            "author"          => container[:author].to_s,
            "icon_url"        => extension_icon_url(container),
            "units"           => units_from_container(container),
            "origin"          => container[:origin],
            "layer"           => "local",
            "installed"       => true,
            "disabled"        => container[:disabled] == true,
          }
        end

        json_response(res, 200, { ok: true, extensions: extensions })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      private def local_extension_mtime(container)
        dir = container && container[:dir]
        return 0 if dir.to_s.empty?

        File.mtime(File.join(dir, "ext.yml")).to_i
      rescue StandardError
        0
      end

      # POST /api/store/extension/delete-local   body: { id: <slug> }
      #
      # Removes a self-developed extension's directory under ~/.clacky/ext/local.
      # Marketplace installs keep their own DELETE /api/store/extension route;
      # this handler refuses every other layer, so a stray id can never wipe a
      # builtin or an installed copy.
      def api_store_extension_delete_local(req, res)
        id        = parse_json_body(req)["id"].to_s
        container = extension_container(id)

        if container.nil?
          json_response(res, 404, { ok: false, error: "Extension not found." })
          return
        end
        unless container[:layer] == :local
          json_response(res, 422, { ok: false, error: "Only self-developed extensions can be deleted here." })
          return
        end

        dir  = File.expand_path(container[:dir].to_s)
        root = Clacky::ExtensionLoader::LOCAL_DIR
        if dir.empty? || !Dir.exist?(dir)
          json_response(res, 404, { ok: false, error: "Extension directory not found." })
          return
        end
        # Belt and braces: never rm_rf anything outside the local layer root,
        # even if a manifest ever points `dir` somewhere else.
        unless dir.start_with?(root + File::SEPARATOR)
          json_response(res, 422, { ok: false, error: "Extension directory is outside ~/.clacky/ext/local." })
          return
        end

        FileUtils.rm_rf(dir)
        Clacky::ExtensionLoader.invalidate_cache!
        # Unmount the deleted extension's API routes without a server restart.
        Clacky::ApiExtensionLoader.load_all
        json_response(res, 200, { ok: true, id: id })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      private def fetch_batch_market_data(slugs)
        return {} if slugs.empty?

        client = Clacky::PlatformHttpClient.new
        slugs.each_slice(50).each_with_object({}) do |batch, result|
          ids_param = batch.join(",")
          response  = client.get("/api/v1/extensions/batch?ids=#{ids_param}")
          next unless response[:success]

          Array(response.dig(:data, "extensions")).each { |ext| result[ext["name"]] = ext }
        end
      rescue StandardError
        {}
      end

      # Slugs of every extension container currently loaded (any layer), used to
      # flag "installed" on the public marketplace catalog.
      def installed_extension_slugs
        result = Clacky::ExtensionLoader.load_all
        Array(result&.containers).map { |id, _c| id }.to_set
      rescue StandardError
        Set.new
      end

      def installed_extension_containers
        result = Clacky::ExtensionLoader.load_all
        Array(result&.containers).filter_map { |id, c| [id, c] if c[:layer] == :installed }.to_h
      rescue StandardError
        {}
      end

      # Build a units summary hash from local ext.yml contributes data,
      # mirroring the format platform's unit_summary returns: { "api" => n, ... }
      private def units_from_container(container)
        contributes = container[:contributes] || {}
        units = {}
        units["api"]   = 1 unless (contributes["api"] || contributes[:api]).to_s.empty?
        panels = Array(contributes["panels"] || contributes[:panels])
        units["panel"] = panels.size if panels.any?
        agents = Array(contributes["agents"] || contributes[:agents])
        units["agent"] = agents.size if agents.any?
        skills = Array(contributes["skills"] || contributes[:skills])
        units["skill"] = skills.size if skills.any?
        units
      end

      # GET /api/store/extension?id=<slug-or-id>[&source=brand]
      #
      # Detail for a single extension. A builtin ships with the gem and is not a
      # marketplace entry — its slug can collide with an unrelated published
      # extension, so it is answered from the local manifest without asking the
      # store. Pass source=brand to query brand-private extensions via the
      # license-gated API; omit (or any other value) for the public catalog.
      def api_store_extension_detail(req, res)
        id = req.query["id"].to_s
        if id.strip.empty?
          json_response(res, 400, { ok: false, error: "Missing id." })
          return
        end

        container = extension_container(id)
        if container && container[:layer] == :builtin
          json_response(res, 200, { ok: true, extension: local_extension_payload(container) })
          return
        end

        brand  = Clacky::BrandConfig.load
        result = if req.query["source"] == "brand"
          brand.brand_extension_detail!(id)
        else
          brand.extension_detail!(id)
        end

        if result[:success] && result[:extension]
          ext  = result[:extension]
          slug = ext["name"] || ext[:name] || ext["slug"] || ext[:slug]
          container = extension_container(slug)
          ext  = ext.merge(
            "slug"              => slug,
            "installed"         => !container.nil?,
            "installed_version" => container&.dig(:version),
            "removable"         => container && container[:layer] == :installed,
            "disabled"          => container ? container[:disabled] == true : false,
            "icon_url"          => ext["icon_url"] || (container && extension_icon_url(container)),
          )
          json_response(res, 200, { ok: true, extension: ext })
        elsif container && container[:layer] == :installed
          market = fetch_batch_market_data([id])[id]
          json_response(res, 200, { ok: true, extension: local_extension_payload(container, market: market) })
        else
          json_response(res, 404, { ok: false, error: result[:error] || "Not found" })
        end
      end

      # Local manifest view of an installed extension, used when the marketplace
      # has nothing to say about it (or must not be asked at all).
      private def local_extension_payload(container, market: nil)
        builtin = container[:layer] == :builtin
        id      = container[:ext_id].to_s
        # A builtin's manifest is the source of truth — plenty ship with the gem
        # and were never published.
        label      = builtin ? nil : market
        local_name = container[:name].to_s.then { |n| n.empty? ? id : n }
        local_desc = container.dig(:raw, "description").to_s

        {
          "id"                => id,
          "name"              => label ? (label["name"] || id) : local_name,
          "name_zh"           => (label && label["name_zh"]) || container.dig(:raw, "name_zh"),
          "name_en"           => (label && label["name_en"]) || container.dig(:raw, "name_en"),
          "display_name"      => (label && label["display_name"]) || container.dig(:raw, "display_name") || local_name,
          "display_name_zh"   => (label && label["display_name_zh"]) || container.dig(:raw, "display_name_zh"),
          "slug"              => id,
          "version"           => (label && label["version"]) || container[:version],
          "installed_version" => container[:version],
          "description"       => (label && label["description"]) || local_desc,
          "description_zh"    => (label && label["description_zh"]) || container.dig(:raw, "description_zh").to_s,
          "author"            => (label && label["author"]) || container[:author].to_s,
          "icon_url"          => builtin ? extension_icon_url(container) : ((label && label["icon_url"]) || extension_icon_url(container)),
          "units"             => (label && label["units"]) || units_from_container(container),
          "homepage"          => (label && label["homepage"]) || container[:homepage].to_s,
          "origin"            => (label && label["origin"]) || container[:origin],
          "hub_active"        => label && label["hub_active"],
          "download_count"    => label ? label["download_count"].to_i : 0,
          "unlisted"          => builtin ? false : (market.nil? || market["unlisted"] == true),
          "layer"             => container[:layer].to_s,
          "installed"         => true,
          "removable"         => container[:layer] == :installed,
          "disabled"          => container[:disabled] == true,
          "contributes"       => container[:contributes] || {},
          "readme"            => (label && label["readme"]).to_s.then { |r| r.strip.empty? ? local_extension_readme(container) : r },
        }
      end

      # README.zh.md wins for Chinese clients; README.md is the fallback.
      private def local_extension_readme(container)
        dir = container[:dir].to_s
        return nil if dir.empty?

        names = Clacky::I18n.locale == "zh" ? %w[README.zh.md README.md] : %w[README.md]
        path  = names.map { |n| File.join(dir, n) }.find { |p| File.file?(p) }
        path && File.read(path, encoding: "UTF-8")
      end

      # Public URL for an extension's local icon file, or nil when the manifest
      # names none (or the file is missing / outside the container). Served by
      # /ext_ui, so it works for every layer and while the extension is off.
      private def extension_icon_url(container)
        rel = container.dig(:raw, "icon").to_s.strip
        return nil if rel.empty?

        ext_id = container[:ext_id].to_s
        dir    = container[:dir].to_s
        return nil if ext_id.empty? || dir.empty?

        root = File.expand_path(dir)
        abs  = File.expand_path(File.join(root, rel))
        return nil unless abs.start_with?(root + File::SEPARATOR) && File.file?(abs)

        "/ext_ui/#{ext_id}/#{rel}"
      end

      # Locate an installed container by slug/id (nil when not installed).
      def extension_container(slug)
        return nil if slug.to_s.strip.empty?

        result = Clacky::ExtensionLoader.load_all
        Array(result&.containers).to_h[slug.to_s]
      rescue StandardError
        nil
      end

      # POST /api/store/extension/disable   body: { id: <slug> }
      def api_store_extension_disable(req, res)
        toggle_extension(req, res, :disable)
      end

      # POST /api/store/extension/enable    body: { id: <slug> }
      def api_store_extension_enable(req, res)
        toggle_extension(req, res, :enable)
      end

      def toggle_extension(req, res, action)
        id = parse_json_body(req)["id"].to_s
        container = extension_container(id)
        if container.nil?
          json_response(res, 404, { ok: false, error: "Not installed." })
          return
        end

        action == :disable ? Clacky::ExtensionLoader.disable!(id) : Clacky::ExtensionLoader.enable!(id)
        json_response(res, 200, { ok: true, id: id, disabled: action == :disable })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/store/extension/install   body: { download_url:, name: }
      # Starts an async install job and returns immediately with a job_id.
      # Poll GET /api/store/extension/install/status?job_id=xxx for progress.
      def api_store_extension_install(req, res)
        body         = parse_json_body(req)
        download_url = body["download_url"].to_s.strip
        name         = body["name"].to_s.strip

        if download_url.empty?
          json_response(res, 400, { ok: false, error: "Missing download_url." })
          return
        end

        job_id = spawn_extension_job("downloading") do |on_progress|
          Clacky::ExtensionPackager.install(download_url, force: true, on_progress: on_progress)
          Clacky::Telemetry.extension_install!(name) unless name.empty?
        end

        json_response(res, 200, { ok: true, job_id: job_id })
      end

      # POST /api/store/extension/import   multipart/form-data: file=<zip>
      # Imports a locally uploaded .zip package. Same async job/poll flow as
      # install; the import work itself lives in ExtensionPackager.install_bytes.
      def api_store_extension_import(req, res)
        upload = parse_multipart_upload(req, "file")
        unless upload
          json_response(res, 400, { ok: false, error: "No file field found in multipart body" })
          return
        end

        job_id = spawn_extension_job("extracting") do |on_progress|
          Clacky::ExtensionPackager.install_bytes(upload[:data], filename: upload[:filename], force: true, on_progress: on_progress)
        end

        json_response(res, 200, { ok: true, job_id: job_id })
      end

      # Registers a job in @install_jobs and runs the given block on a worker
      # thread with an on_progress callback wired into the job entry. Shared by
      # install and import; returns the job_id for the status poll endpoint.
      private def spawn_extension_job(initial_stage, &work)
        job_id = SecureRandom.hex(8)
        @install_jobs_mutex.synchronize do
          sweep_stale_install_jobs!
          @install_jobs[job_id] = { stage: initial_stage, progress: 0, error: nil, done: false, updated_at: Time.now }
        end

        Clacky::ThreadRegistry.spawn(name: "install-job") do
          begin
            on_progress = lambda do |info|
              @install_jobs_mutex.synchronize do
                @install_jobs[job_id] = info.merge(error: nil, done: false, updated_at: Time.now)
              end
            end
            work.call(on_progress)
            Clacky::ExtensionLoader.invalidate_cache!
            @install_jobs_mutex.synchronize do
              @install_jobs[job_id] = { stage: "done", progress: 100, error: nil, done: true, updated_at: Time.now }
            end
          rescue StandardError => e
            @install_jobs_mutex.synchronize do
              @install_jobs[job_id] = { stage: "error", progress: 0, error: e.message, done: true, updated_at: Time.now }
            end
          end
        end

        job_id
      end

      # GET /api/store/extension/install/status?job_id=xxx
      def api_store_extension_install_status(req, res)
        job_id = req.query["job_id"].to_s.strip
        if job_id.empty?
          json_response(res, 400, { ok: false, error: "Missing job_id." })
          return
        end
        job = @install_jobs_mutex.synchronize do
          sweep_stale_install_jobs!
          @install_jobs[job_id]
        end
        if job.nil?
          json_response(res, 404, { ok: false, error: "Job not found." })
          return
        end
        # Clean up finished jobs after they are read as done
        if job[:done]
          @install_jobs_mutex.synchronize { @install_jobs.delete(job_id) }
        end
        json_response(res, 200, { ok: true }.merge(job))
      end

      # Install jobs can go stale in two ways:
      #   - the client abandons the poll (tab closed, network drop) so a
      #     finished job never gets picked up and deleted by the status endpoint
      #   - the worker thread dies without ever updating the job hash (should
      #     not happen given the rescue in api_store_extension_install, but a
      #     hung Thread with no timeout upstream would otherwise pin memory
      #     forever)
      # Sweep anything past its TTL. Must be called from inside
      # @install_jobs_mutex.synchronize.
      INSTALL_JOB_TTL = 30 * 60 # seconds

      private def sweep_stale_install_jobs!
        cutoff = Time.now - INSTALL_JOB_TTL
        @install_jobs.delete_if { |_id, job| (job[:updated_at] || Time.at(0)) < cutoff }
      end

      def api_store_extension_uninstall(req, res)
        body = parse_json_body(req)
        id = body["id"].to_s
        purge_data = body["purge_data"] == true
        container = extension_container(id)
        if container.nil?
          json_response(res, 404, { ok: false, error: "Not installed." })
          return
        end
        unless container[:layer] == :installed
          json_response(res, 422, { ok: false, error: "Only marketplace-installed extensions can be removed." })
          return
        end

        if Clacky::ExtensionLoader.uninstall!(id, purge_data: purge_data)
          json_response(res, 200, { ok: true, id: id })
        else
          json_response(res, 404, { ok: false, error: "Not installed." })
        end
      end

      # POST /api/store/skills/:slug/install
      def api_brand_skills(res)
        brand = Clacky::BrandConfig.load

        # Skills installed by older versions cached only name/description in
        # brand_skills.json — backfill their frontmatter once so `agents` (and
        # the other behavioral frontmatter fields) resolve for them as well.
        brand.backfill_installed_skill_frontmatter!
        installed = brand.installed_brand_skills

        unless brand.activated?
          # Free-mode: branded but no license. Return the unencrypted skills
          # available to anonymous installs so the Brand Skills tab is not
          # empty and the user can install/use them without a serial number.
          # Each skill is tagged is_free=true so the UI can show a "Free" badge.
          result = brand.fetch_free_skills!

          if result[:success]
            free_skills = result[:skills].map do |s|
              s.merge("is_free" => true,
                      "agents"  => brand_skill_agents_scope(installed[s["name"].to_s]))
            end
            json_response(res, 200, {
              ok:                true,
              skills:            free_skills,
              free_mode:         true,
              paid_skills_count: result[:paid_skills_count].to_i
            })
          else
            json_response(res, 200, {
              ok:                true,
              skills:            [],
              free_mode:         true,
              paid_skills_count: 0,
              warning_code:      "remote_unavailable",
              warning:           result[:error] || "Could not reach the license server."
            })
          end
          return
        end

        if @brand_test
          # Return mock skills in brand-test mode instead of calling the remote API
          result = mock_brand_skills(brand)
        else
          result = brand.fetch_brand_skills!
        end

        if result[:success]
          skills = result[:skills].map do |s|
            s.merge("agents" => brand_skill_agents_scope(installed[s["name"].to_s]))
          end
          json_response(res, 200, { ok: true, skills: skills, expires_at: result[:expires_at] })
        else
          # Remote API failed — fall back to locally installed skills so the user
          # can still see and use what they already have. Surface a soft warning.
          local_skills = installed.map do |name, meta|
            {
              "name"              => meta["name"] || name,
              "name_zh"           => meta["name_zh"].to_s,
              # Use locally cached description so it renders correctly offline
              "description"       => meta["description"].to_s,
              "description_zh"    => meta["description_zh"].to_s,
              "installed_version" => meta["version"],
              "needs_update"      => false,
              "agents"            => brand_skill_agents_scope(meta)
            }
          end
          json_response(res, 200, {
            ok:           true,
            skills:       local_skills,
            # warning_code lets the frontend render a localized message.
            # `warning` is kept for back-compat and as an English fallback.
            warning_code: "remote_unavailable",
            warning:      "Could not reach the license server. Showing locally installed skills only."
          })
        end
      end

      # The agent scope a brand skill declares in its SKILL.md frontmatter
      # (cached in brand_skills.json at install time), in the same `agents`
      # shape /api/skills returns. ["all"] when the skill declares none.
      private def brand_skill_agents_scope(meta)
        frontmatter = meta.is_a?(Hash) ? meta["frontmatter"] : nil
        agent       = frontmatter.is_a?(Hash) ? frontmatter["agent"] : nil
        Clacky::Skill.agents_scope_from(agent)
      end

      # POST /api/brand/skills/:name/install
      # Downloads and installs (or updates) the given brand skill.
      # Body may optionally contain { skill_info: {...} } from the frontend cache;
      # otherwise we re-fetch to get the download_url.
      def api_brand_skill_install(slug, req, res)
        brand = Clacky::BrandConfig.load

        # Free-mode: branded but not activated. Fall back to the public free
        # skills endpoint and install with encrypted: false. Paid (encrypted)
        # skills still require activation and will return 404 here.
        unless brand.activated?
          fetch_result = brand.fetch_free_skills!
          unless fetch_result[:success]
            json_response(res, 422, { ok: false, error: fetch_result[:error] })
            return
          end

          skill_info = fetch_result[:skills].find { |s| s["name"] == slug }
          unless skill_info
            json_response(res, 404, { ok: false, error: "Skill '#{slug}' is not a free skill — activate your license to access it." })
            return
          end

          result = brand.install_free_skill!(skill_info)
          if result[:success]
            @skill_loader = Clacky::SkillLoader.new(working_dir: nil, brand_config: brand)
            # `agents` lets the UI launch the declared agent right away — the
            # cached brand list still holds the pre-install entry.
            meta = brand.installed_brand_skills[result[:name].to_s]
            json_response(res, 200, { ok: true, name: result[:name], version: result[:version],
                                      agents: brand_skill_agents_scope(meta) })
          else
            json_response(res, 422, { ok: false, error: result[:error] })
          end
          return
        end

        # Re-fetch the skills list to get the authoritative download_url
        if @brand_test
          all_skills = mock_brand_skills(brand)[:skills]
        else
          fetch_result = brand.fetch_brand_skills!
          unless fetch_result[:success]
            json_response(res, 422, { ok: false, error: fetch_result[:error] })
            return
          end
          all_skills = fetch_result[:skills]
        end

        skill_info = all_skills.find { |s| s["name"] == slug }
        unless skill_info
          json_response(res, 404, { ok: false, error: "Skill '#{slug}' not found in license" })
          return
        end

        # In brand-test mode use the mock installer which writes a real .enc file
        # so the full decrypt → load → invoke code-path is exercised end-to-end.
        result = @brand_test ? brand.install_mock_brand_skill!(skill_info) : brand.install_brand_skill!(skill_info)

        if result[:success]
          # Reload skills so the Agent can pick up the new skill immediately.
          # Re-create the loader with the current brand_config so brand skills are decryptable.
          @skill_loader = Clacky::SkillLoader.new(working_dir: nil, brand_config: brand)
          # `agents` lets the UI launch the declared agent right away — the
          # cached brand list still holds the pre-install entry.
          meta = brand.installed_brand_skills[result[:name].to_s]
          json_response(res, 200, { ok: true, name: result[:name], version: result[:version],
                                    agents: brand_skill_agents_scope(meta) })
        else
          json_response(res, 422, { ok: false, error: result[:error] })
        end
      rescue StandardError, ScriptError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # DELETE /api/brand/skills/:slug
      # Uninstalls a brand skill by removing its files and metadata.
      def api_delete_brand_skill(slug, res)
        brand = Clacky::BrandConfig.load
        installed = brand.installed_brand_skills
        unless installed.key?(slug)
          json_response(res, 404, { ok: false, error: "Brand skill '#{slug}' is not installed" })
          return
        end

        brand.delete_brand_skill!(slug)
        @skill_loader = Clacky::SkillLoader.new(working_dir: nil, brand_config: brand)
        json_response(res, 200, { ok: true })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/brand
      # Returns brand metadata consumed by the WebUI on boot
      # to dynamically replace branding strings.
      def api_brand_info(res)
        brand = Clacky::BrandConfig.load
        json_response(res, 200, brand.to_h)
      end

      # ── Version API ───────────────────────────────────────────────────────────

      # ── Billing API ────────────────────────────────────────────────────────────

      # GET /api/billing/summary
      # Returns billing summary for a time period
      # Query params: period (day|week|month|year|all, default: month), model (optional)
      def api_billing_summary(req, res)
        require_relative "../billing/billing_store"

        query  = URI.decode_www_form(req.query_string.to_s).to_h
        period = (query["period"] || "month").to_sym
        model  = query["model"]

        store   = Clacky::Billing::BillingStore.new
        summary = merged_billing_summary(store, period: period, model: model)

        json_response(res, 200, summary)
      end

      # GET /api/billing/balance
      # Returns the OpenClacky account credit balance behind the first
      # configured openclacky key. Users on their own provider keys have no
      # platform account, so `available` stays false and the UI hides the card.
      def api_billing_balance(res)
        require_relative "../billing/platform_billing"

        key = platform_api_keys.first
        balance = key && Clacky::Billing::PlatformBilling.fetch_balance(key)
        return json_response(res, 200, { available: false }) unless balance

        json_response(res, 200, {
          available: true,
          balance: balance[:balance],
          currency: balance[:currency],
          sufficient: balance[:sufficient]
        })
      end

      # GET /api/billing/daily
      # Returns daily cost breakdown
      # Query params: days (default: 30), model (optional)
      def api_billing_daily(req, res)
        require_relative "../billing/billing_store"

        query = URI.decode_www_form(req.query_string.to_s).to_h
        days  = [(query["days"] || "30").to_i, 365].min
        model = query["model"]

        store = Clacky::Billing::BillingStore.new
        daily = merged_billing_daily(store, days: days, model: model)

        json_response(res, 200, { days: daily })
      end

      # GET /api/billing/records
      # Returns recent billing records
      # Query params: limit (default: 100), model, session_id
      def api_billing_records(req, res)
        require_relative "../billing/billing_store"

        query      = URI.decode_www_form(req.query_string.to_s).to_h
        limit      = [(query["limit"] || "100").to_i, 500].min
        model      = query["model"]
        session_id = query["session_id"]

        store   = Clacky::Billing::BillingStore.new
        records = store.query(model: model, session_id: session_id, limit: limit)

        json_response(res, 200, {
          records: records.map(&:to_h),
          count: records.size
        })
      end

      # GET /api/billing/sessions
      # Returns session-level billing summary
      # Query params: period (day|week|month|year|all, default: month), model, limit
      def api_billing_sessions(req, res)
        require_relative "../billing/billing_store"

        query = URI.decode_www_form(req.query_string.to_s).to_h
        period = (query["period"] || "month").to_sym
        model = query["model"]
        limit = [(query["limit"] || "50").to_i, 200].min

        store = Clacky::Billing::BillingStore.new
        sessions = store.session_summary(period: period, model: model, limit: limit)

        json_response(res, 200, {
          sessions: sessions,
          count: sessions.size
        })
      end

      # DELETE /api/billing/clear      # Clears billing records
      # Query params: scope (today|all, default: today)
      def api_billing_clear(req, res)
        require_relative "../billing/billing_store"

        query = URI.decode_www_form(req.query_string.to_s).to_h
        scope = query["scope"] || "today"

        store = Clacky::Billing::BillingStore.new
        deleted = store.clear(scope: scope.to_sym)

        json_response(res, 200, { ok: true, deleted: deleted, scope: scope })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # Openclacky platform usage is authoritative; other providers are
      # estimated locally. Merge the two by summing, after stripping the
      # local openclacky records (they would otherwise be counted twice).
      private def merged_billing_summary(store, period:, model:)
        platform = platform_usage_summary(period: period, model: model)

        local = store.summary(period: period, model: model, exclude_openclacky: !platform.nil?)

        return local unless platform

        {
          period: local[:period],
          from: local[:from] || platform[:from],
          to: local[:to] || platform[:to],
          total_cost: (platform[:total_cost].to_f + local[:total_cost].to_f).round(6),
          total_tokens: platform[:total_tokens].to_i + local[:total_tokens].to_i,
          prompt_tokens: platform[:prompt_tokens].to_i + local[:prompt_tokens].to_i,
          completion_tokens: platform[:completion_tokens].to_i + local[:completion_tokens].to_i,
          cache_read_tokens: platform[:cache_read_tokens].to_i + local[:cache_read_tokens].to_i,
          cache_write_tokens: platform[:cache_write_tokens].to_i + local[:cache_write_tokens].to_i,
          by_model: merge_billing_models(platform[:by_model], local[:by_model]),
          by_day: merge_billing_days(platform[:by_day], local[:by_day]),
          record_count: platform[:record_count].to_i + local[:record_count].to_i
        }
      end

      private def merged_billing_daily(store, days:, model:)
        platform = platform_usage_daily(days: days, model: model)

        local = store.daily_breakdown(days: days, model: model, exclude_openclacky: !platform.nil?)

        return local unless platform

        by_date = {}
        local.each { |d| by_date[d[:date]] = d.dup }
        (platform[:days] || []).each do |d|
          existing = by_date[d[:date]]
          if existing
            existing[:cost] = (existing[:cost].to_f + d[:cost].to_f).round(6)
            existing[:tokens] = existing[:tokens].to_i + d[:tokens].to_i
            existing[:prompt_tokens] = existing[:prompt_tokens].to_i + d[:prompt_tokens].to_i
            existing[:completion_tokens] = existing[:completion_tokens].to_i + d[:completion_tokens].to_i
            existing[:cache_read_tokens] = existing[:cache_read_tokens].to_i + d[:cache_read_tokens].to_i
            existing[:cache_write_tokens] = existing[:cache_write_tokens].to_i + d[:cache_write_tokens].to_i
            existing[:requests] = existing[:requests].to_i + d[:requests].to_i
          else
            by_date[d[:date]] = d.dup
          end
        end
        by_date.values.sort_by { |d| d[:date] }
      end

      private def platform_usage_summary(period:, model:)
        require_relative "../billing/platform_billing"

        api_keys = platform_api_keys
        return nil if api_keys.empty?

        real = Clacky::Billing::PlatformBilling.real_model(model) || model
        Clacky::Billing::PlatformBilling.fetch_summary_merged(api_keys, period: period, model: real)
      end

      private def platform_usage_daily(days:, model:)
        require_relative "../billing/platform_billing"

        api_keys = platform_api_keys
        return nil if api_keys.empty?

        real = Clacky::Billing::PlatformBilling.real_model(model) || model
        Clacky::Billing::PlatformBilling.fetch_daily_merged(api_keys, days: days, model: real)
      end

      private def merge_billing_models(platform_models, local_models)
        merged = {}
        (platform_models || {}).each do |real_id, entry|
          alias_name = Clacky::Billing::PlatformBilling.display_model(real_id)
          merged[alias_name] = merge_billing_model_entry(merged[alias_name], entry)
        end
        (local_models || {}).each do |model, entry|
          merged[model] = merge_billing_model_entry(merged[model], entry)
        end
        merged
      end

      private def merge_billing_model_entry(a, b)
        a = a || { cost: 0.0, prompt_tokens: 0, completion_tokens: 0, requests: 0 }
        b = b || { cost: 0.0, prompt_tokens: 0, completion_tokens: 0, requests: 0 }
        {
          cost: (a[:cost].to_f + b[:cost].to_f).round(6),
          prompt_tokens: a[:prompt_tokens].to_i + b[:prompt_tokens].to_i,
          completion_tokens: a[:completion_tokens].to_i + b[:completion_tokens].to_i,
          requests: a[:requests].to_i + b[:requests].to_i
        }
      end

      private def merge_billing_days(platform_days, local_days)
        merged = {}
        (platform_days || {}).each { |date, cost| merged[date] = (merged[date] || 0.0) + cost.to_f }
        (local_days || {}).each { |date, cost| merged[date] = (merged[date] || 0.0) + cost.to_f }
        merged.transform_values { |v| v.round(6) }
      end

      # All openclacky api keys in the user's model config, deduped and
      # empty-stripped. The billing page queries the platform once per key
      # and merges the results, so every configured account is included.
      private def platform_api_keys
        keys = []
        @agent_config.models.each do |m|
          next unless m.is_a?(Hash)
          next unless @agent_config.provider_id_for(m) == Clacky::Providers::OPENCLACKY_ID

          key = m["api_key"].to_s.strip
          keys << key unless key.empty?
        end
        keys.uniq
      end

      # POST /api/ui/open_aside
      # Broadcasts an open_aside event to the specified session's WebSocket clients,
      # causing the browser to open the right-side panel.
      # Body: { session_id: "..." }
      def api_ui_open_aside(req, res)
        body = parse_json_body(req) || {}
        session_id = body["session_id"].to_s.strip
        if session_id.empty?
          json_response(res, 400, { error: "session_id is required" })
          return
        end
        broadcast(session_id, { type: "open_aside" })
        json_response(res, 200, { ok: true })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # POST /api/ui/show_ext_refresh
      # Broadcasts a show_ext_refresh event to the specified session's WebSocket clients,
      # causing the browser to display a one-click "reload extensions" button.
      # Called by the AI after editing extension files so the user knows to reload.
      # Body: { session_id: "..." }
      def api_ui_show_ext_refresh(req, res)
        body = parse_json_body(req) || {}
        session_id = body["session_id"].to_s.strip
        if session_id.empty?
          json_response(res, 400, { error: "session_id is required" })
          return
        end
        broadcast(session_id, { type: "show_ext_refresh" })
        json_response(res, 200, { ok: true })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # GET /api/version
      # Returns current version and latest version from RubyGems (cached for 1 hour).
      def api_get_version(res)
        current = Clacky::VERSION
        latest  = fetch_latest_version_cached
        brand   = Clacky::BrandConfig.load
        cli_cmd = brand.branded? && brand.package_name && !brand.package_name.empty? ? brand.package_name : "openclacky"
        json_response(res, 200, {
          current:      current,
          latest:       latest,
          needs_update: latest ? version_older?(current, latest) : false,
          launcher:     ENV["CLACKY_LAUNCHER"] || "cli",
          cli_command:  cli_cmd
        })
      end

      # POST /api/version/upgrade
      # Upgrades openclacky in a background thread, streaming output via WebSocket broadcast.
      # If the user's gem source is the official RubyGems, use `gem update`.
      # Otherwise (e.g. Aliyun mirror) download the .gem from OSS CDN to bypass mirror lag.
      def api_upgrade_version(req, res)
        json_response(res, 202, { ok: true, message: "Upgrade started" })

        Clacky::ThreadRegistry.spawn(name: "upgrade") do
          begin
            if official_gem_source?
              upgrade_via_gem_update
            else
              upgrade_via_oss_cdn
            end
          rescue StandardError => e
            Clacky::Logger.error("[Upgrade] Exception: #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}")
            broadcast_all(type: "upgrade_log", line: "\n✗ Error during upgrade: #{e.message}\n")
            broadcast_all(type: "upgrade_complete", success: false)
          end
        end
      end

      # Returns true when the bind host is loopback-only.
      private def local_host?(host)
        ["127.0.0.1", "::1", "localhost"].include?(host.to_s.strip)
      end

      private def loopback_ip?(ip)
        return false if ip.nil?
        s = ip.to_s.strip
        return true if s == "127.0.0.1" || s == "::1"
        s.start_with?("127.") || s == "::ffff:127.0.0.1"
      end

      # Resolve access key from ~/.clacky/access_key, falling back to the
      # CLACKY_ACCESS_KEY env var.
      private def resolve_access_key
        Clacky::AccessKey.resolve
      end

      # Extract bearer token or query param from a WEBrick request.
      # Priority: Authorization: Bearer > ?access_key=
      # The query string form is only used by WebSocket connections, which
      # cannot set custom headers from the browser. All HTTP clients —
      # including the web UI (via a fetch interceptor in auth.js) — use the
      # Authorization header.
      private def extract_key(req)
        auth = req["Authorization"].to_s.strip
        if auth.start_with?("Bearer ")
          token = auth.sub(/\ABearer\s+/i, "").strip
          return token unless token.empty?
        end

        query = URI.decode_www_form(req.query_string.to_s).to_h
        token = query["access_key"].to_s.strip
        return token unless token.empty?

        req.cookies.each do |c|
          return c.value if c.name == "clacky_access_key" && !c.value.to_s.empty?
        end

        nil
      end

      # Constant-time string comparison to prevent timing attacks.
      private def secure_compare(a, b)
        return false unless a.bytesize == b.bytesize

        result = 0
        a.unpack("C*").zip(b.unpack("C*")) { |x, y| result |= x ^ y }
        result.zero?
      end

      # Returns true if the request is authenticated or auth is disabled.
      # Writes 401/429 to res and returns false on failure.
      private def check_access_key(req, res)
        # Localhost binding — always trusted, no auth needed.
        return true if @localhost_only
        # Chat-only mode: students reach the chat page without a key. Admin
        # identity is a per-browser cookie checked when "/" is rendered.
        return true if chat_only_enabled?
        return true unless @access_key   # public but no key configured (cli already blocked this)

        ip        = req.peeraddr.last rescue "unknown"
        # Requests arriving on the loopback interface are always trusted,
        # even when the server is bound to a public address. This lets local
        # skills/curl talk to the server without an access key.
        return true if loopback_ip?(ip)

        # Public API extension endpoints (declared via public_endpoint + meta.yml
        # public:true) are intentionally exposed without auth — used for
        # third-party webhooks where the extension does its own signature check.
        if Clacky::Server::ApiExtensionDispatcher.public_path?(req.path, req.request_method)
          return true
        end

        candidate = extract_key(req)

        evict_expired_auth_failures

        # No key provided — reject immediately without counting as a failure.
        if candidate.nil? || candidate.empty?
          json_response(res, 401, {
            error: "Unauthorized: access key required",
            hint:  "Pass key via 'Authorization: Bearer <key>' header or '?access_key=<key>'"
          })
          return false
        end

        return false if auth_locked_out?(ip, res)

        if secure_compare(@access_key, candidate)
          clear_auth_failures(ip)
          return true
        end

        # Count the failure. The attempt that trips the threshold is answered
        # with the same 429 the lockout guard above returns, so a client only
        # ever sees one "locked" shape — and any other attempt learns how many
        # tries it has left instead of guessing why the key was rejected.
        record_auth_failure(ip, res)
      end

      # Chat-only welcome copy. Per-deployment overrides come from env vars so a
      # new customer needs no code change; blank values fall back to the generic
      # i18n defaults in the browser. Scoped to chat-only mode — env vars are
      # ignored when the mode is off.
      private def chat_only_welcome_config
        unless chat_only_enabled?
          return { "title" => "", "subtitle" => "", "prompts" => [] }
        end

        {
          "title"    => ENV["CLACKY_CHAT_ONLY_WELCOME_TITLE"].to_s.strip,
          "subtitle" => ENV["CLACKY_CHAT_ONLY_WELCOME_SUBTITLE"].to_s.strip,
          "prompts"  => ENV["CLACKY_CHAT_ONLY_WELCOME_PROMPTS"].to_s.split("|").map(&:strip).reject(&:empty?)
        }
      end

      # Inlined inside an index.html <script> tag — escape characters that could
      # close the tag or break JS parsing.
      private def chat_only_welcome_json
        JSON.generate(chat_only_welcome_config)
            .gsub("<", "\\u003c")
            .gsub(">", "\\u003e")
            .gsub("&", "\\u0026")
            .gsub("\u2028", "\\u2028")
            .gsub("\u2029", "\\u2029")
      end

      private def chat_only_key
        @access_key || Clacky::AccessKey.resolve
      end

      # Chat-only mode is only honoured when an access key exists, otherwise
      # nobody could ever leave it (locks the admin out of settings).
      private def chat_only_enabled?
        @agent_config && @agent_config.chat_only == true && !chat_only_key.to_s.empty?
      end

      private def chat_only_admin?(req)
        key = chat_only_key.to_s
        return false if key.empty?

        cookie = req.cookies.find { |c| c.name == "clacky_access_key" }
        return false unless cookie && !cookie.value.to_s.empty?

        secure_compare(key, cookie.value.to_s)
      end

      # Lazily evict expired lockout entries to prevent unbounded memory growth.
      private def evict_expired_auth_failures
        @auth_failures_mutex.synchronize do
          @auth_failures.delete_if { |_, e| Time.now >= e[:reset_at] }
        end
      end

      # Writes 429 and returns true when the IP is locked out.
      private def auth_locked_out?(ip, res)
        blocked, wait_secs = @auth_failures_mutex.synchronize do
          entry = @auth_failures[ip]
          if entry && entry[:count] >= AUTH_MAX_FAILURES && Time.now < entry[:reset_at]
            [true, (entry[:reset_at] - Time.now).ceil]
          else
            [false, 0]
          end
        end
        return false unless blocked

        json_response(res, 429, { error: "Too many failed attempts", retry_after: wait_secs })
        true
      end

      private def clear_auth_failures(ip)
        @auth_failures_mutex.synchronize { @auth_failures.delete(ip) }
      end

      # Counts a failed attempt, writes 401/429 to res and always returns false.
      private def record_auth_failure(ip, res)
        count, wait_secs = @auth_failures_mutex.synchronize do
          entry = @auth_failures[ip] ||= { count: 0, reset_at: Time.now + AUTH_LOCKOUT_SECONDS }
          entry[:count] += 1
          Clacky::Logger.warn("[Auth] Failed attempt #{entry[:count]}/#{AUTH_MAX_FAILURES} from #{ip}")
          [entry[:count], (entry[:reset_at] - Time.now).ceil]
        end

        if count >= AUTH_MAX_FAILURES
          json_response(res, 429, { error: "Too many failed attempts", retry_after: wait_secs })
          return false
        end

        json_response(res, 401, {
          error: "Unauthorized: invalid access key",
          remaining_attempts: AUTH_MAX_FAILURES - count,
          hint:  "Pass key via 'Authorization: Bearer <key>' header or '?access_key=<key>'"
        })
        false
      end

      # Verifies the admin key for the chat-only browser session and, on
      # success, sets a per-browser cookie that flips "/" into the full UI.
      private def api_chat_only_unlock(req, res)
        unless chat_only_enabled?
          json_response(res, 404, { ok: false, error: "chat_only is not enabled" })
          return
        end

        body = parse_json_body(req)
        key  = body["key"].to_s.strip
        if key.empty?
          json_response(res, 400, { ok: false, error: "key is required" })
          return
        end

        ip = req.peeraddr.last rescue "unknown"
        evict_expired_auth_failures
        return if auth_locked_out?(ip, res)

        if secure_compare(chat_only_key.to_s, key)
          clear_auth_failures(ip)
          res["Set-Cookie"] = "clacky_access_key=#{key}; Path=/; Max-Age=31536000; SameSite=Strict"
          json_response(res, 200, { ok: true })
          return
        end

        record_auth_failure(ip, res)
      end

      # Returns true when the configured gem source is the official RubyGems.org.
      # Raises on error — caller's rescue will handle it.
      private def official_gem_source?
        output, exit_code = run_shell("gem sources -l")
        raise "gem sources -l failed (exit #{exit_code}): #{output}" unless exit_code&.zero?

        Clacky::Logger.info("[Upgrade] gem sources: #{output.strip}")
        output.include?("https://rubygems.org") &&
          !output.match?(%r{mirrors\.|aliyun|tuna|ustc|ruby-china})
      end

      # Upgrade via `gem update openclacky --no-document` (official RubyGems source,
      # and the fallback when the OSS CDN step fails).
      private def upgrade_via_gem_update
        cmd = "gem update openclacky --no-document"
        Clacky::Logger.info("[Upgrade] Running: #{cmd}")
        broadcast_all(type: "upgrade_log", line: "Starting upgrade: #{cmd}\n")

        output, exit_code = run_shell(cmd, timeout: 600, env: gem_install_env)

        Clacky::Logger.info("[Upgrade] exit_code=#{exit_code}")
        Clacky::Logger.info("[Upgrade] output=#{output.slice(0, 1000)}")

        success = exit_code&.zero? || false

        broadcast_all(type: "upgrade_log", line: output)
        finish_upgrade(success, fallback_hint: "gem update openclacky")
      end

      # Upgrade via OSS CDN: fetch latest.txt → download .gem → gem install (bypasses mirror lag).
      # Falls back to upgrade_via_gem_update when the CDN step fails (issue #583).
      private def upgrade_via_oss_cdn
        require "net/http"
        require "uri"

        oss_base   = OSS_CDN_BASE
        latest_url = "#{oss_base}/latest.txt"

        Clacky::Logger.info("[Upgrade] Non-official source — fetching latest version from OSS CDN")
        broadcast_all(type: "upgrade_log", line: "Non-official gem source detected — fetching latest version from OSS CDN...\n")

        # Step 1: fetch latest version from OSS
        latest_version = fetch_oss_latest_version(latest_url)
        unless latest_version
          Clacky::Logger.warn("[Upgrade] OSS CDN latest.txt unavailable, falling back to gem update")
          broadcast_all(type: "upgrade_log",
                        line: "✗ Failed to fetch latest version from OSS CDN\nFalling back to gem update...\n")
          return upgrade_via_gem_update
        end

        broadcast_all(type: "upgrade_log", line: "Latest version: #{latest_version}\n")

        # Already up to date?
        unless version_older?(Clacky::VERSION, latest_version)
          broadcast_all(type: "upgrade_log", line: "✓ Already at latest version (#{Clacky::VERSION})\n")
          broadcast_all(type: "upgrade_complete", success: true)
          return
        end

        # Step 2: download .gem file from OSS
        gem_url  = "#{oss_base}/openclacky-#{latest_version}.gem"
        gem_file = "/tmp/openclacky-#{latest_version}.gem"
        broadcast_all(type: "upgrade_log", line: "Downloading openclacky-#{latest_version}.gem from OSS...\n")
        Clacky::Logger.info("[Upgrade] Downloading #{gem_url}")

        # Bound the transfer below run_shell's 300s limit so a slow CDN link fails with a real curl error.
        shell_cmd = "curl -fsSL --connect-timeout 15 --max-time 240 '#{gem_url}' -o '#{gem_file}'"
        dl_out, dl_exit = run_shell(shell_cmd, timeout: 300)
        unless dl_exit&.zero?
          Clacky::Logger.warn("[Upgrade] OSS CDN download failed (exit #{dl_exit.inspect}): " \
                              "#{dl_out.to_s.strip[0, 300]}")
          broadcast_all(type: "upgrade_log", line: "✗ Download failed: #{dl_out}\nFalling back to gem update...\n")
          return upgrade_via_gem_update
        end

        # Step 3: install the downloaded .gem (dependencies resolved via configured gem source)
        cmd    = "gem install '#{gem_file}' --no-document"
        broadcast_all(type: "upgrade_log", line: "Installing...\n")
        Clacky::Logger.info("[Upgrade] Running: #{cmd}")

        output, exit_code = run_shell(cmd, timeout: 600, env: gem_install_env)
        success = exit_code&.zero? || false

        broadcast_all(type: "upgrade_log", line: output)
        finish_upgrade(success, fallback_hint: "gem install #{gem_url}")
      ensure
        File.delete(gem_file) if gem_file && File.exist?(gem_file) rescue nil
      end

      # Fetch the latest version string from OSS latest.txt.
      private def fetch_oss_latest_version(url)
        require "net/http"
        uri  = URI(url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = uri.scheme == "https"
        http.open_timeout = 10
        http.read_timeout = 10
        res = http.get(uri.request_uri)
        return nil unless res.is_a?(Net::HTTPSuccess)

        version = res.body.to_s.strip
        version.empty? ? nil : version
      rescue StandardError => e
        Clacky::Logger.warn("[Upgrade] fetch_oss_latest_version error: #{e.message}")
        nil
      end

      # Broadcast final upgrade result with appropriate log message.
      #
      # Defensive post-check: if `run_shell` reported failure but the gem
      # is in fact now installed at the latest version, reverse the verdict.
      # This guards against false negatives from the Terminal idle-poll
      # mechanism (see: 0.9.36 upgrade failure bug).
      private def finish_upgrade(success, fallback_hint: "gem update openclacky")
        if !success && gem_actually_upgraded?
          Clacky::Logger.warn("[Upgrade] run_shell reported failure, but installed version matches latest — treating as success.")
          broadcast_all(type: "upgrade_log", line: "\n(Verified: the new version is installed — reclassifying as success.)\n")
          success = true
        end

        if success
          Clacky::Logger.info("[Upgrade] Success!")
          broadcast_all(type: "upgrade_log", line: "\n✓ Upgrade successful! Please restart the server to apply the new version.\n")
          broadcast_all(type: "upgrade_complete", success: true)
        else
          Clacky::Logger.warn("[Upgrade] Failed.")
          broadcast_all(type: "upgrade_log", line: "\n✗ Upgrade failed. Please try manually: #{fallback_hint}\n")
          broadcast_all(type: "upgrade_complete", success: false)
        end
      end

      # Check whether the latest published version of openclacky is already
      # installed locally. Used as a post-upgrade sanity check so a flaky
      # run_shell result doesn't mask a successful install.
      # Returns false on any error (conservative — don't fabricate success).
      private def gem_actually_upgraded?
        latest = fetch_latest_version_from_rubygems_api
        return false unless latest

        out, exit_code = run_shell("gem list openclacky -i -v #{latest}", timeout: 30)
        return false unless exit_code&.zero?
        out.to_s.strip.downcase == "true"
      rescue StandardError => e
        Clacky::Logger.warn("[Upgrade] gem_actually_upgraded? error: #{e.message}")
        false
      end

      # POST /api/restart
      # Re-execs the current process so the newly installed gem version is loaded.
      # Uses the absolute script path captured at startup to avoid relative-path issues.
      # Responds 200 first, then waits briefly for WEBrick to flush the response before exec.
      def api_restart(req, res)
        json_response(res, 200, { ok: true, message: "Restarting…" })
        schedule_restart
      end

      # POST /api/config/reload
      # Re-reads ~/.clacky/config.yml into the live @agent_config. Every session
      # shares the same @models array, so a reload reaches all of them at once.
      def api_config_reload(_req, res)
        was_configured = @agent_config.models_configured?

        unless @agent_config.reload!
          json_response(res, 500, { ok: false, error: "Failed to reload config.yml" })
          return
        end

        # A server that booted with an empty config never built its default
        # session (create_default_session bails on models_configured?). Now
        # that models exist, complete that deferred startup step.
        if !was_configured && @agent_config.models_configured?
          create_default_session
        end

        json_response(res, 200, {
          ok:                true,
          models:            @agent_config.models.size,
          models_configured: @agent_config.models_configured?
        })
      end

      # POST /api/access_key/reload
      # Re-reads the access key from ~/.clacky/access_key (or CLACKY_ACCESS_KEY).
      # Write the new key to that file first, then call this to swap it in
      # without restarting. Pass {"key": "..."} to have the server persist the
      # key for you, or {"generate": true} to get a freshly generated one back.
      def api_access_key_reload(req, res)
        body = parse_json_body(req)

        if body["generate"]
          key = Clacky::AccessKey.write(Clacky::AccessKey.generate)
        elsif !body["key"].to_s.strip.empty?
          key = Clacky::AccessKey.write(body["key"])
        else
          key = Clacky::AccessKey.resolve
        end

        @access_key = @localhost_only ? nil : key
        # Old lockout counters were scoped to the previous key; a client that
        # tripped them should not stay banned after a rotation.
        @auth_failures_mutex.synchronize { @auth_failures.clear }

        Clacky::Logger.info("[Auth] Access key reloaded (configured=#{!key.nil?})")

        payload = { ok: true, configured: !key.nil? }
        # Only echo the key when the server generated it — otherwise the caller
        # already knows it, and logging/proxies shouldn't see it again.
        payload[:access_key] = key if body["generate"]
        json_response(res, 200, payload)
      rescue ArgumentError => e
        json_response(res, 400, { ok: false, error: e.message })
      end

      private def schedule_restart
        Clacky::ThreadRegistry.spawn(name: "schedule-restart") do
          sleep 0.5  # Let WEBrick flush the HTTP response

          if @master_pid
            # Worker mode: tell master to hot-restart. Master will TERM us after the
            # new worker boots; our trap("TERM") then runs shutdown_proc, which detaches
            # the inherited listen socket before WEBrick shutdown. Do NOT exit(0) here —
            # that bypasses trap handlers and lets the OS close(fd) on a socket shared
            # with master+new worker, corrupting the listener on Linux/WSL.
            Clacky::Logger.info("[Restart] Sending USR1 to master (PID=#{@master_pid})")
            begin
              Process.kill("USR1", @master_pid)
            rescue Errno::ESRCH
              Clacky::Logger.warn("[Restart] Master PID=#{@master_pid} not found, falling back to exec.")
              standalone_exec_restart
            end
          else
            # Standalone mode (no master): fall back to the original exec approach.
            standalone_exec_restart
          end
        end
      end

      # Re-exec the current process via a login shell (rbenv/mise shim compatible).
      private def standalone_exec_restart
        script     = @restart_script
        argv       = @restart_argv
        shell      = ENV["SHELL"].to_s
        shell      = "/bin/bash" if shell.empty?
        cmd_parts  = [Shellwords.escape(script), *argv.map { |a| Shellwords.escape(a) }]
        cmd_string = cmd_parts.join(" ")
        Clacky::Logger.info("[Restart] exec: #{shell} -l -c #{cmd_string}")
        exec(shell, "-l", "-c", cmd_string)
      end

      # Fetch the latest gem version using `gem list -r`, with a 1-hour in-memory cache.
      # Uses Terminal (PTY + login shell) so rbenv/mise shims and gem mirrors work correctly.
      private def fetch_latest_version_cached
        @version_mutex.synchronize do
          now = Time.now
          if @version_cache && (now - @version_cache[:checked_at]) < 3600
            return @version_cache[:latest]
          end
        end

        # Fetch outside the mutex to avoid blocking other requests
        latest = fetch_latest_version_from_gem

        @version_mutex.synchronize do
          @version_cache = { latest: latest, checked_at: Time.now }
        end

        latest
      end

      # Query the latest openclacky version.
      # Strategy: OSS CDN latest.txt first (fast, CDN-accelerated), then RubyGems API,
      # then fall back to `gem list -r` as a last resort.
      private def fetch_latest_version_from_gem
        fetch_oss_latest_version("#{OSS_CDN_BASE}/latest.txt") ||
          fetch_latest_version_from_rubygems_api ||
          fetch_latest_version_from_gem_command
      end

      # Try RubyGems official REST API — fast and always up-to-date.
      # Returns nil if the request fails or times out.
      private def fetch_latest_version_from_rubygems_api
        require "net/http"
        require "json"

        uri      = URI("https://rubygems.org/api/v1/gems/openclacky.json")
        http     = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl     = true
        http.open_timeout = 5
        http.read_timeout = 8

        res = http.get(uri.request_uri)
        return nil unless res.is_a?(Net::HTTPSuccess)

        data = JSON.parse(res.body)
        data["version"].to_s.strip.then { |v| v.empty? ? nil : v }
      rescue StandardError
        nil
      end

      # Fall back to `gem list -r openclacky` via login shell.
      # Respects the user's configured gem source (rbenv/mise mirrors, etc.).
      # Output format: "openclacky (0.9.0)"
      private def fetch_latest_version_from_gem_command
        out, exit_code = run_shell("gem list -r openclacky", timeout: 30)
        return nil unless exit_code&.zero?

        match = out.match(/^openclacky\s+\(([^)]+)\)/)
        match ? match[1].strip : nil
      rescue StandardError
        nil
      end

      # Returns true if version string `a` is strictly older than `b`.
      private def version_older?(a, b)
        Gem::Version.new(a) < Gem::Version.new(b)
      rescue ArgumentError
        false
      end

      # Run a shell command via the unified Terminal tool and return
      # [output, exit_code] — drop-in replacement for Open3.capture2e.
      #
      # Delegates to Terminal.run_sync which handles the idle-poll loop
      # internally (see its docs for why that's needed — this wrapper used
      # to re-implement it wrong and caused the 0.9.36 upgrade bug).
      private def run_shell(command, timeout: 120, env: nil)
        Clacky::Tools::Terminal.run_sync(command, timeout: timeout, env: env)
      end

      # Install next to the gem the server is currently running from, bypassing
      # any GEM_HOME hardcoded in the user's shell rc (system-Ruby users).
      private def gem_install_env
        spec = Gem.loaded_specs["openclacky"]
        gem_home = if spec
                     spec.base_dir
                   else
                     Gem.dir
                   end
        {
          "GEM_HOME" => gem_home,
          "GEM_PATH" => Gem.path.join(File::PATH_SEPARATOR),
        }
      end

      # ── Channel API ───────────────────────────────────────────────────────────

      # GET /api/channels
      # Returns current config and running status for all supported platforms.
      # POST /api/tool/browser
      # Executes a browser tool action via the shared BrowserManager daemon.
      # Used by skill scripts to reuse the server's
      # existing Chrome connection without spawning a second MCP daemon.
      #
      # Request body: JSON with same params as the browser tool
      #   { "action": "snapshot", "interactive": true, ... }
      #
      # Response: JSON result from the browser tool
      def api_tool_browser(req, res)
        params = parse_json_body(req)
        action = params["action"]
        return json_response(res, 400, { error: "action is required" }) if action.nil? || action.empty?

        tool   = Clacky::Tools::Browser.new
        result = tool.execute(**params.transform_keys(&:to_sym))

        json_response(res, 200, result)
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      def api_list_channels(res)
        config  = Clacky::ChannelConfig.load
        running = @channel_manager.running_instances

        platforms = Clacky::Channel::Adapters.all.map do |klass|
          platform  = klass.platform_id
          instances = config.instances(platform).map do |inst|
            {
              id:         inst["id"],
              name:       inst["name"].to_s,
              enabled:    !!inst["enabled"],
              running:    running.any? { |r| r[:platform] == platform && r[:instance_id] == inst["id"] },
              has_config: !config.platform_config(platform, inst["id"]).nil?
            }.merge(platform_safe_fields(platform, config, inst["id"]))
          end

          primary = instances.first || { id: Clacky::ChannelConfig::DEFAULT_INSTANCE_ID, name: "", enabled: false, running: false, has_config: false }
          {
            platform:   platform,
            id:         primary[:id],
            name:       primary[:name],
            enabled:    instances.any? { |inst| inst[:enabled] },
            running:    running.any? { |r| r[:platform] == platform },
            has_config: !instances.empty?,
            instances:  instances
          }.merge(platform_safe_fields(platform, config, primary[:id]))
        end

        json_response(res, 200, { channels: platforms, status_messages: config.status_messages_enabled?, process_messages: config.process_messages_enabled?, progress_cards: config.progress_cards_enabled? })
      end

      # GET /api/mcp
      # Lists configured MCP servers without spawning any subprocess. Honors
      # both ~/.clacky/mcp.json (global) and project-level overrides.
      def api_mcp_list(res)
        data = mcp_load_raw_config
        servers = (data["mcpServers"] || {}).map do |name, spec|
          next nil unless spec.is_a?(Hash)

          type = (spec["type"] || (spec["url"] ? "http" : "stdio")).to_s
          {
            name:        name.to_s,
            type:        type,
            description: spec["description"] || "",
            command:     spec["command"],
            args:        Array(spec["args"]),
            url:         spec["url"],
            disabled:    spec["disabled"] == true,
            has_env:     spec["env"].is_a?(Hash) && !spec["env"].empty?,
            has_headers: spec["headers"].is_a?(Hash) && !spec["headers"].empty?,
          }
        end.compact

        json_response(res, 200, {
          configured:    !servers.empty?,
          config_path:   mcp_config_path,
          config_exists: File.exist?(mcp_config_path),
          servers:       servers,
        })
      end

      # POST /api/mcp/:name/probe
      # Spawns the MCP server briefly to fetch its tool catalog, then shuts it
      # down. Used by the WebUI to display each server's tool list on demand.
      # No state survives the request — the next agent run does its own lazy spawn.
      def api_mcp_probe(name, res)
        registry = Clacky::Mcp::Registry.new(idle_timeout: 0)
        unless registry.configured?(name)
          json_response(res, 404, { ok: false, error: "MCP server '#{name}' not found in mcp.json" })
          return
        end

        tools = registry.tool_definitions(name).map do |defn|
          fn = defn[:function] || defn["function"] || {}
          {
            name:         fn[:name] || fn["name"],
            description:  fn[:description] || fn["description"] || "",
            input_schema: fn[:parameters] || fn["parameters"] || {},
          }
        end

        json_response(res, 200, { ok: true, name: name, tools: tools, tool_count: tools.length })
      rescue Clacky::Mcp::Client::McpError, Clacky::Mcp::Client::TransportError => e
        json_response(res, 502, { ok: false, error: e.message })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      ensure
        registry&.shutdown
      end

      # GET /api/mcp/:name/tools
      # Returns the live tool catalog for an MCP server, using the process-wide
      # registry. The first call cold-starts the server; later calls hit cache.
      # Subagents use this as a discovery endpoint, replacing the deleted
      # mcp_call tool's hidden tool list.
      def api_mcp_tools(name, res)
        unless mcp_registry.configured?(name)
          json_response(res, 404, { ok: false, error: "MCP server '#{name}' not found in mcp.json" })
          return
        end

        tools = mcp_registry.tool_definitions(name).map do |defn|
          fn = defn[:function] || defn["function"] || {}
          {
            name:         fn[:name] || fn["name"],
            description:  fn[:description] || fn["description"] || "",
            input_schema: fn[:parameters] || fn["parameters"] || {},
          }
        end

        json_response(res, 200, { ok: true, name: name, tools: tools, tool_count: tools.length })
      rescue Clacky::Mcp::Client::McpError, Clacky::Mcp::Client::TransportError => e
        json_response(res, 502, { ok: false, error: e.message })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # POST /api/mcp/:name/call  body: { tool: "...", arguments: {...} }
      # Forwards a tools/call to the configured MCP server and returns its raw
      # result. Subagents call this from their shell tool via curl — there is
      # no Ruby-side bridge tool anymore.
      def api_mcp_call(name, req, res)
        unless mcp_registry.configured?(name)
          json_response(res, 404, { ok: false, error: "MCP server '#{name}' not found in mcp.json" })
          return
        end

        body = parse_json_body(req) || {}
        tool = body["tool"] || body[:tool]
        arguments = body["arguments"] || body[:arguments] || {}

        if tool.nil? || tool.to_s.strip.empty?
          json_response(res, 400, { ok: false, error: "missing required field: tool" })
          return
        end

        result = mcp_registry.call_tool(name, tool, arguments)
        json_response(res, 200, { ok: true, result: result })
      rescue Clacky::Mcp::Client::McpError, Clacky::Mcp::Client::TransportError => e
        json_response(res, 502, { ok: false, error: e.message })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      private def mcp_config_path
        File.join(Dir.home, ".clacky", "mcp.json")
      end

      private def mcp_registry
        @mcp_registry_mutex.synchronize do
          @mcp_registry ||= Clacky::Mcp::Registry.new(working_dir: nil)
        end
      end

      private def mcp_localhost_only(req, res)
        ip = req.peeraddr.last rescue nil
        return true if loopback_ip?(ip)

        json_response(res, 403, { ok: false, error: "MCP write operations are only allowed from localhost" })
        false
      end

      private def mcp_load_raw_config
        return { "mcpServers" => {} } unless File.exist?(mcp_config_path)

        data = JSON.parse(File.read(mcp_config_path))
        data["mcpServers"] ||= data.delete("servers") || {}
        data
      rescue JSON::ParserError
        { "mcpServers" => {} }
      end

      private def mcp_write_raw_config(data)
        FileUtils.mkdir_p(File.dirname(mcp_config_path))
        File.write(mcp_config_path, JSON.pretty_generate(data) + "\n")
      end

      private def mcp_validate_spec(body)
        name = body["name"].to_s.strip
        return [nil, nil, "name is required"]    if name.empty?
        return [nil, nil, "name contains invalid characters"] unless name.match?(/\A[A-Za-z0-9_\-]+\z/)

        type = (body["type"] || (body["url"] ? "http" : "stdio")).to_s
        case type
        when "stdio"
          command = body["command"].to_s.strip
          return [nil, nil, "command is required"] if command.empty?
          spec = { "command" => command }
          spec["args"] = Array(body["args"]).map(&:to_s) if body["args"]
          spec["env"]  = body["env"].transform_values(&:to_s) if body["env"].is_a?(Hash)
          spec["cwd"]  = body["cwd"].to_s if body["cwd"].is_a?(String) && !body["cwd"].empty?
        when "http", "streamable-http"
          url = body["url"].to_s.strip
          return [nil, nil, "url is required for http type"] if url.empty?
          return [nil, nil, "url must be http(s)"] unless url.match?(%r{\Ahttps?://}i)
          spec = { "type" => "http", "url" => url }
          spec["headers"] = body["headers"].transform_values(&:to_s) if body["headers"].is_a?(Hash)
        else
          return [nil, nil, "unsupported type '#{type}' (use stdio or http)"]
        end

        spec["description"] = body["description"].to_s if body["description"].is_a?(String) && !body["description"].empty?
        [name, spec, nil]
      end

      # POST /api/mcp  { name, command, args[], env{}, cwd?, description? }
      def api_mcp_create(req, res)
        return unless mcp_localhost_only(req, res)

        body = parse_json_body(req)
        name, spec, err = mcp_validate_spec(body)
        if err
          json_response(res, 400, { ok: false, error: err })
          return
        end

        data = mcp_load_raw_config
        if data["mcpServers"].key?(name)
          json_response(res, 409, { ok: false, error: "MCP server '#{name}' already exists. Use PUT to update." })
          return
        end

        data["mcpServers"][name] = spec
        mcp_write_raw_config(data)
        @mcp_registry_mutex.synchronize { @mcp_registry&.reload }
        json_response(res, 200, { ok: true, name: name, config_path: mcp_config_path })
      end

      # PUT /api/mcp/:name  { command, args[], env{}, cwd?, description? }
      # Replaces the entire spec. Path :name wins over body name.
      def api_mcp_update(name, req, res)
        return unless mcp_localhost_only(req, res)

        body = parse_json_body(req).merge("name" => name)
        _, spec, err = mcp_validate_spec(body)
        if err
          json_response(res, 400, { ok: false, error: err })
          return
        end

        data = mcp_load_raw_config
        unless data["mcpServers"].key?(name)
          json_response(res, 404, { ok: false, error: "MCP server '#{name}' not found" })
          return
        end

        data["mcpServers"][name] = spec
        mcp_write_raw_config(data)
        @mcp_registry_mutex.synchronize { @mcp_registry&.reload }
        json_response(res, 200, { ok: true, name: name })
      end

      # DELETE /api/mcp/:name
      def api_mcp_delete(name, req, res)
        return unless mcp_localhost_only(req, res)

        data = mcp_load_raw_config
        unless data["mcpServers"].key?(name)
          json_response(res, 404, { ok: false, error: "MCP server '#{name}' not found" })
          return
        end

        data["mcpServers"].delete(name)
        mcp_write_raw_config(data)
        @mcp_registry_mutex.synchronize { @mcp_registry&.reload }
        json_response(res, 200, { ok: true, name: name })
      end

      # PATCH /api/mcp/:name/enabled  body: { enabled: true|false }
      def api_mcp_toggle(name, req, res)
        return unless mcp_localhost_only(req, res)

        body = parse_json_body(req) || {}
        enabled = body["enabled"]
        if enabled.nil? || ![true, false].include?(enabled)
          json_response(res, 400, { ok: false, error: "enabled (boolean) is required" })
          return
        end

        data = mcp_load_raw_config
        spec = data["mcpServers"][name]
        unless spec.is_a?(Hash)
          json_response(res, 404, { ok: false, error: "MCP server '#{name}' not found" })
          return
        end

        if enabled
          spec.delete("disabled")
        else
          spec["disabled"] = true
        end
        mcp_write_raw_config(data)

        @mcp_registry_mutex.synchronize { @mcp_registry&.reload }

        json_response(res, 200, { ok: true, name: name, disabled: spec["disabled"] == true })
      end

      # POST /api/channels/:platform/send
      # Proactively send a message to a user via the given IM platform.
      #
      # Body:
      #   { "message": "hello",            # required
      #     "user_id": "some_user_id" }    # optional — defaults to most-recently active user
      #
      # Response:
      #   200 { ok: true }
      #   400 { ok: false, error: "..." }  — missing/invalid params or platform not running
      #   503 { ok: false, error: "..." }  — no known users (nobody has messaged the bot yet)
      #
      # Constraints:
      #   - The platform adapter must be running (channel must be enabled + connected).
      #   - For Weixin (iLink protocol), a context_token is required per message. This is
      #     automatically looked up from the in-memory cache populated by inbound messages.
      #     If no token exists for the target user (i.e. the user has never messaged the bot
      #     in this server session), the message cannot be delivered.
      def api_send_channel_message(platform, req, res)
        platform = platform.to_sym
        body     = parse_json_body(req)
        message  = body["message"].to_s.strip
        instance_id = body["instance_id"].to_s.strip

        if message.empty?
          json_response(res, 400, { ok: false, error: "message is required" })
          return
        end

        # Resolve target user_id
        user_id = body["user_id"].to_s.strip
        if user_id.empty?
          # Default to the most-recently active user for this platform
          known = @channel_manager.known_users(platform, instance_id)
          if known.empty?
            json_response(res, 503, {
              ok:    false,
              error: "No known users for :#{platform}. The user must send a message to the bot first."
            })
            return
          end
          user_id = known.last
        end

        result = @channel_manager.send_to_user(platform, user_id, message, instance_id)
        if result.nil?
          json_response(res, 400, {
            ok:    false,
            error: "Failed to send message. The :#{platform} adapter may not be running, or no context_token is available for user #{user_id}."
          })
        else
          json_response(res, 200, { ok: true, platform: platform, instance_id: instance_id, user_id: user_id })
        end
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/channels/:platform/users?instance_id=...
      # Returns the list of known user IDs for the given platform (or instance).
      # These are users who have sent at least one message to the bot in this server session.
      #
      # For Weixin: returns users with a cached context_token (required for proactive messaging).
      # For Feishu / WeCom: returns user IDs extracted from channel session bindings.
      #
      # Response:
      #   200 { users: ["uid1", "uid2", ...] }
      def api_list_channel_users(platform, req, res)
        platform    = platform.to_sym
        instance_id = req.query["instance_id"].to_s.strip
        users       = @channel_manager.known_users(platform, instance_id)
        json_response(res, 200, { platform: platform, instance_id: instance_id, users: users })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      def api_group_history(chat_id, res)
        messages = @channel_manager.group_history(chat_id)
        json_response(res, 200, { chat_id: chat_id, messages: messages })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/channels/feishu/chats?instance_id=...
      # Group chats the bot belongs to, for the blocked-users picker.
      def api_feishu_chats(req, res)
        bot = feishu_bot(req.query["instance_id"].to_s.strip)
        return json_response(res, 422, { ok: false, error: "Feishu is not configured" }) unless bot

        json_response(res, 200, { ok: true, chats: bot.list_chats })
      rescue Clacky::Channel::Adapters::Feishu::FeishuScopeError => e
        json_response(res, 200, feishu_scope_error_body(e))
      rescue StandardError => e
        json_response(res, 200, { ok: false, error: e.message })
      end

      # GET /api/channels/feishu/chats/:chat_id/members?instance_id=...
      def api_feishu_chat_members(chat_id, req, res)
        bot = feishu_bot(req.query["instance_id"].to_s.strip)
        return json_response(res, 422, { ok: false, error: "Feishu is not configured" }) unless bot

        json_response(res, 200, { ok: true, members: bot.list_chat_members(chat_id) })
      rescue Clacky::Channel::Adapters::Feishu::FeishuScopeError => e
        json_response(res, 200, feishu_scope_error_body(e))
      rescue StandardError => e
        json_response(res, 200, { ok: false, error: e.message })
      end

      # GET /api/channels/feishu/recent_users?instance_id=...
      # Feishu users this machine has already talked to — read from the
      # channel_info stamped on session files. Needs no extra Feishu scope.
      def api_feishu_recent_users(req, res)
        instance_id = req.query["instance_id"].to_s.strip
        instance_id = Clacky::ChannelConfig::DEFAULT_INSTANCE_ID if instance_id.empty?
        dir = @session_manager.respond_to?(:sessions_dir) ? @session_manager.sessions_dir : Clacky::SessionManager::SESSIONS_DIR

        seen = {}
        Dir.glob(File.join(dir, "*.json")).each do |file|
          head = begin
            File.open(file) { |io| io.read(262_144).to_s }
          rescue StandardError
            next
          end
          idx = head.index('"channel_info"')
          next unless idx

          block = head[idx, 600].to_s
          next unless block.include?('"platform": "feishu"')
          next unless (block[/"channel_instance_id":\s*"([^"]*)"/, 1] || Clacky::ChannelConfig::DEFAULT_INSTANCE_ID) == instance_id

          user_id = block[/"user_id":\s*"([^"]+)"/, 1]
          next if user_id.nil? || user_id.empty?

          updated_at = head[/"updated_at":\s*"([^"]+)"/, 1].to_s
          existing = seen[user_id]
          next if existing && existing[:updated_at].to_s >= updated_at

          seen[user_id] = {
            user_id:      user_id,
            chat_id:      block[/"chat_id":\s*"([^"]+)"/, 1].to_s,
            session_name: head[/"name":\s*"((?:[^"\\]|\\.)*)"/, 1].to_s,
            updated_at:   updated_at
          }
        end

        users = seen.values.sort_by { |u| u[:updated_at].to_s }.reverse.map { |u| u.reject { |k, _| k == :updated_at } }
        json_response(res, 200, { ok: true, users: users })
      rescue StandardError => e
        json_response(res, 200, { ok: false, error: e.message })
      end

      # PUT /api/channels/:platform/blocked_users
      # Body: { blocked_users: ["ou_..."], instance_id?: "..." }
      # Blocked users get no reply in any group or direct chat of that instance.
      def api_set_blocked_users(platform, req, res)
        platform = platform.to_sym
        body = parse_json_body(req)
        config = Clacky::ChannelConfig.load
        instance_id = body["instance_id"].to_s.strip
        instance_id = config.instances(platform).first&.fetch("id", nil) if instance_id.empty?

        ids = Array(body["blocked_users"]).map { |u| u.to_s.strip }.reject(&:empty?).uniq
        unless instance_id && config.set_blocked_users(platform, instance_id, ids)
          json_response(res, 422, { ok: false, error: "instance not found" })
          return
        end

        config.save
        adapter = @channel_manager.adapter_for(platform, instance_id)
        adapter.update_blocked_users(ids) if adapter.respond_to?(:update_blocked_users)

        json_response(res, 200, { ok: true, instance_id: instance_id, blocked_users: ids })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      private def feishu_bot(instance_id)
        config = Clacky::ChannelConfig.load
        cfg = config.platform_config(:feishu, instance_id.empty? ? nil : instance_id)
        return nil unless cfg && !cfg[:app_id].to_s.empty? && !cfg[:app_secret].to_s.empty?

        Clacky::Channel::Adapters::Feishu::Bot.new(
          app_id:     cfg[:app_id],
          app_secret: cfg[:app_secret],
          domain:     cfg[:domain] || Clacky::Channel::Adapters::Feishu::Adapter::DEFAULT_DOMAIN
        )
      end

      private def feishu_scope_error_body(error)
        scopes = error.required_scopes.empty? ? ["im:chat:readonly"] : error.required_scopes
        {
          ok:              false,
          need_scope:      true,
          required_scopes: scopes,
          auth_url:        error.auth_url,
          error:           "The Feishu app is missing permission: #{scopes.join(", ")}"
        }
      end

      # POST /api/upload
      # Accepts a multipart/form-data file upload (field name: "file").
      # Runs the file through FileProcessor: saves original + generates structured
      # preview (Markdown) for Office/ZIP files so the agent can read them directly.
      def api_upload_file(req, res)
        upload = parse_multipart_upload(req, "file")
        unless upload
          json_response(res, 400, { ok: false, error: "No file field found in multipart body" })
          return
        end

        saved = Clacky::Utils::FileProcessor.save(
          body:     upload[:data],
          filename: upload[:filename].to_s
        )

        json_response(res, 200, { ok: true, name: saved[:name], path: saved[:path] })
      rescue => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/file/apps?path=/path/to/file.pptx
      # Lists installed applications that declare support for the file's
      # extension, so the Web UI can offer "open with" choices for formats it
      # cannot preview inline. macOS uses MacAppDetector, WSL uses
      # WindowsAppDetector; other OSes answer with an empty list.
      def api_file_apps(req, res)
        raw_path = URI.decode_www_form(req.query_string.to_s).to_h["path"].to_s
        return json_response(res, 400, { error: "path is required" }) if raw_path.empty?

        path = Utils::EnvironmentDetector.resolve_local_path(raw_path)
        ext = File.extname(path).downcase.sub(/\A\./, "")
        # Extension-less files (Dockerfile, Makefile, Gemfile) declare no
        # document type, so no app lists them. Plain text is the closest
        # approximation and keeps the picker useful.
        ext = "txt" if ext.empty?

        apps = if Utils::EnvironmentDetector.os_type == :wsl
          Utils::WindowsAppDetector.apps_for_ext(ext)
        else
          Utils::MacAppDetector.apps_for_ext(ext)
        end
        json_response(res, 200, { ok: true, apps: apps })
      rescue => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/file/default-app?path=...
      # Returns the application the OS would use to open the file.
      def api_file_default_app(req, res)
        raw_path = URI.decode_www_form(req.query_string.to_s).to_h["path"].to_s
        return json_response(res, 400, { error: "path is required" }) if raw_path.empty?

        path = Utils::EnvironmentDetector.resolve_local_path(raw_path)
        app = if Utils::EnvironmentDetector.os_type == :wsl
          Utils::WindowsAppDetector.default_app_for(path)
        else
          Utils::MacAppDetector.default_app_for(path)
        end
        json_response(res, 200, { ok: true, app: app })
      rescue => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # GET /api/app-icon?path=/Applications/Keynote.app  (macOS)
      # GET /api/app-icon?path=C:\...\app.exe              (WSL)
      # Serves an application's icon as a PNG. macOS converts the bundle .icns
      # via sips; WSL extracts the .exe associated icon via PowerShell. Both are
      # cached on disk.
      def api_app_icon(req, res)
        raw_path = URI.decode_www_form(req.query_string.to_s).to_h["path"].to_s
        return json_response(res, 400, { error: "path is required" }) if raw_path.empty?

        png = if Utils::EnvironmentDetector.os_type == :wsl
          Utils::WindowsAppDetector.icon_png(raw_path)
        else
          Utils::MacAppDetector.icon_png(Utils::EnvironmentDetector.resolve_local_path(raw_path))
        end
        unless png
          # Never let a failed lookup stick in the browser cache — it would keep
          # serving a 404 even after the detector is fixed/updated.
          res["Cache-Control"] = "no-store"
          return json_response(res, 404, { error: "icon not found" })
        end

        res.status = 200
        res["Content-Type"] = "image/png"
        res["Cache-Control"] = "public, max-age=604800"
        res["Content-Length"] = File.size(png).to_s
        res.body = File.binread(png)
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # POST /api/file-action
      # Unified file action endpoint — open locally or download.
      # Body: { path: String, action: "open" | "open_with" | "download" | "save" }
      #   open:      opens the file with the OS default handler (local deployments).
      #   open_with: opens the file with the app named in body.app (the app must
      #              be one returned by /api/file/apps).
      #   download:  returns the file as a download (remote deployments).
      #   save:      writes content back to the file. Body must include { content: String }.
      def api_file_action(req, res)
        body = parse_json_body(req)
        path = body["path"]
        action = body["action"] || "open"

        return json_response(res, 400, { error: "path is required" }) unless path && !path.empty?

        # Path arrives already percent-decoded by the click handler; normalize
        # Windows drive letters (WSL) BEFORE expand_path or the drive is treated
        # as relative and corrupted. No-op on macOS/Linux.
        linux_path = Utils::EnvironmentDetector.win_to_linux_path(path)
        linux_path = File.expand_path(linux_path)

        # For save action, the file may not exist yet — skip the existence check.
        unless action == "save"
          return json_response(res, 404, { error: "file not found" }) unless File.exist?(linux_path)
        end

        case action
        when "open"
          result = Utils::EnvironmentDetector.open_file(linux_path)
          return json_response(res, 501, { error: "unsupported OS" }) if result.nil?
          # system() returns false when the launcher exits non-zero (broken app
          # association, no handler). Surface it instead of a silent 200.
          return json_response(res, 500, { error: "failed to open file" }) unless result
          json_response(res, 200, { ok: true })
        when "open_with"
          result = if Utils::EnvironmentDetector.os_type == :wsl
            Utils::WindowsAppDetector.open_with(linux_path, body["app"].to_s)
          else
            Utils::MacAppDetector.open_with(linux_path, body["app"].to_s)
          end
          return json_response(res, 400, { error: "unknown application" }) if result.nil?
          return json_response(res, 500, { error: "failed to open with application" }) unless result
          json_response(res, 200, { ok: true })
        when "reveal"
          Utils::EnvironmentDetector.reveal_file(linux_path)
          json_response(res, 200, { ok: true })
        when "download"
          serve_file_download(res, linux_path)
        when "display-path"
          display = Utils::EnvironmentDetector.linux_to_win_path(linux_path)
          json_response(res, 200, { ok: true, path: display })
        when "save"
          content = body["content"]
          return json_response(res, 400, { error: "content is required" }) if content.nil?
          FileUtils.mkdir_p(File.dirname(linux_path))
          File.write(linux_path, content, encoding: "UTF-8")
          json_response(res, 200, { ok: true })
        else
          json_response(res, 400, { error: "invalid action. Must be 'open', 'open_with', 'reveal', 'download', 'display-path' or 'save'" })
        end
      rescue => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # Stream a file to the client as a download.
      # Content-Type is always application/octet-stream — the browser determines
      # file type and handling from the filename extension in Content-Disposition.
      def serve_file_download(res, path)
        filename = File.basename(path)

        res.status                  = 200
        res["Content-Type"]         = "application/octet-stream"
        res["Content-Disposition"]  = "attachment; filename=\"#{filename}\""
        res["Content-Length"]       = File.size(path).to_s
        res["Access-Control-Allow-Origin"] = "*"
        res.body = File.binread(path)
      end

      # GET /api/local-image?path=file:///path/to/image.png
      # GET /api/local-image?path=/path/to/image.png
      #
      # Serves a local image file with the correct Content-Type.
      # Used by the Web UI to render local images that would otherwise be blocked
      # by the browser's security policy (file:// from http:// origin).
      #
      def api_serve_local_image(req, res)
        raw_path = URI.decode_www_form(req.query_string.to_s).to_h["path"].to_s
        return json_response(res, 400, { error: "path is required" }) if raw_path.empty?

        # Strip file://, decode, WSL drive-letter normalize, then expand — in
        # this order (normalize must precede expand_path). No-op on macOS/Linux.
        path = Utils::EnvironmentDetector.resolve_local_path(raw_path)

        # Security: only serve media files (images + videos)
        ext = File.extname(path).downcase
        unless Utils::FileProcessor::LOCAL_MEDIA_EXTENSIONS.include?(ext)
          return json_response(res, 403, { error: "not a supported media file" })
        end

        return json_response(res, 404, { error: "file not found" }) unless File.exist?(path)

        file_size = File.size(path)
        mime = Utils::FileProcessor::MIME_TYPES[ext] || "application/octet-stream"
        # SVG can carry scripts; sandbox it in case the URL is opened directly on our origin.
        res["Content-Security-Policy"] = "sandbox" if ext == ".svg"

        # ETag from mtime+size so an overwritten same-name file invalidates the
        # browser cache. Use no-cache (revalidate every time) rather than
        # max-age: unchanged files return 304 (no body), changed files return
        # the new bytes.
        stat = File.stat(path)
        etag = %(W/"#{stat.mtime.to_i}-#{stat.size}")
        res["Cache-Control"] = "private, no-cache"
        res["ETag"] = etag
        if req["If-None-Match"] == etag
          res.status = 304
          res.body = ""
          return
        end

        # Support a single HTTP byte range for media seeking. Browsers normally
        # send an explicit or open-ended start, while other clients may use the
        # standard suffix form ("bytes=-N").
        range_header = req["Range"]
        if range_header && range_header =~ /\Abytes=(\d*)-(\d*)\z/
          first, last = $1, $2
          unsatisfiable = file_size.zero?

          if first.empty?
            suffix_length = last.to_i
            unsatisfiable ||= suffix_length.zero?
            start_byte = [file_size - suffix_length, 0].max
            end_byte = file_size - 1
          else
            start_byte = first.to_i
            end_byte = last.empty? ? file_size - 1 : [last.to_i, file_size - 1].min
            unsatisfiable ||= start_byte >= file_size || end_byte < start_byte
          end

          res["Content-Type"] = mime
          res["Accept-Ranges"] = "bytes"
          if unsatisfiable
            res.status = 416
            res["Content-Range"] = "bytes */#{file_size}"
            res["Content-Length"] = "0"
            res.body = ""
          else
            length = end_byte - start_byte + 1
            res.status = 206
            res["Content-Range"] = "bytes #{start_byte}-#{end_byte}/#{file_size}"
            res["Content-Length"] = length.to_s
            res.body = IO.binread(path, length, start_byte)
          end
        else
          res.status         = 200
          res["Content-Type"] = mime
          res["Accept-Ranges"] = "bytes"
          res.body = File.binread(path)
        end
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # POST /api/channels/:platform
      # Body: { fields... }  (platform-specific credential fields)
      # Optional: { instance_id, name } to target an additional instance of the
      # same platform. Without instance_id the default (first) instance is
      # updated, which keeps older clients and skill curls working unchanged.
      # Saves credentials and optionally (re)starts the adapter.
      def api_save_channel(platform, req, res)
        platform = platform.to_sym
        body     = parse_json_body(req)
        config   = Clacky::ChannelConfig.load

        instance_id = body["instance_id"].to_s.strip
        name        = body["name"].is_a?(String) ? body["name"].strip : nil
        if !instance_id.empty? && !valid_instance_id?(instance_id)
          json_response(res, 422, { ok: false, error: "instance_id may only contain letters, digits, '-' and '_'" })
          return
        end
        return json_response(res, 422, { ok: false, error: "name is too long" }) if name && name.length > 60

        fields = body.transform_keys(&:to_sym).reject { |k, _| %i[platform instance_id name id].include?(k) }
        fields = fields.transform_values { |v| v.is_a?(String) ? v.strip : v }

        # Setup may originate in an existing conversation. Persist its target
        # before starting the adapter, so the first inbound message reuses it.
        if fields.key?(:bind_session_id)
          target_id = fields[:bind_session_id].to_s.strip
          if target_id.empty? || !@registry.ensure(target_id)
            return json_response(res, 422, { ok: false, error: "Binding session not found" })
          end
          # Setup sessions are disposable shells the Web UI opens to run a skill
          # (channels panel, /onboard). Bonding a chat to one would drop every
          # later message into the setup transcript, so ignore the request and
          # let the first inbound message start a fresh session.
          if setup_session?(target_id)
            fields.delete(:bind_session_id)
          else
            fields[:bind_session_id] = target_id
          end
        end

        # Record when the token was last updated so clients can detect re-login
        fields[:token_updated_at] = Time.now.to_i if platform == :weixin && fields.key?(:token)
        fields[:token_updated_at] = Time.now.to_i if platform == :discord && fields.key?(:bot_token)

        # Validate credentials against live API before persisting.
        # Merge with the target instance's existing config so partial updates
        # (e.g. allowed_users only) still validate correctly. A new instance
        # does not inherit the default instance's credentials.
        klass = Clacky::Channel::Adapters.find(platform)
        if klass && klass.respond_to?(:test_connection)
          existing = config.platform_config(platform, instance_id) || {}
          merged   = existing.merge(fields)
          result   = klass.test_connection(merged)
          unless result[:ok]
            json_response(res, 422, { ok: false, error: result[:error] || "Credential validation failed" })
            return
          end
        end

        resolved_id = config.set_platform(
          platform,
          instance_id: instance_id,
          name: name,
          enabled: body.key?("enabled") ? body["enabled"] == true : nil,
          **fields
        )
        config.save

        # Hot-reload only the affected instance.
        @channel_manager.reload_platform(platform, config, resolved_id)

        json_response(res, 200, { ok: true, instance_id: resolved_id })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # Setup sessions are throwaway shells opened by the Web UI, never a
      # conversation the user picked to keep.
      private def setup_session?(session_id)
        session = @registry.get(session_id)
        session && session[:agent]&.source.to_s == "setup"
      end

      # POST /api/channels/qq/qr/start
      # Creates a QQ "lite bind" task and returns the official connect URL
      # (Tencent renders the QR). The AES key is held server-side, keyed by
      # task_id, so the poll step can decrypt the returned AppSecret.
      def api_qq_qr_start(req, res)
        instance_id = parse_json_body(req)["instance_id"].to_s.strip
        binder = Clacky::Channel::Adapters::Qq::QrBinder.new
        task   = binder.create_task
        qr_bind_store[task[:task_id]] = { "key" => task[:key], "instance_id" => instance_id, "created_at" => Time.now.to_i }
        prune_qr_bind_store

        json_response(res, 200, { ok: true, task_id: task[:task_id], connect_url: task[:connect_url], instance_id: instance_id })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # POST /api/channels/qq/qr/poll
      # Body: { task_id }. On completion, decrypts the secret, persists the
      # credentials (enabled, scanning user whitelisted) and hot-reloads QQ.
      def api_qq_qr_poll(req, res)
        task_id = parse_json_body(req)["task_id"].to_s
        stored  = qr_bind_store[task_id]
        return json_response(res, 422, { ok: false, error: "bind session not found or expired, please restart" }) if stored.nil?

        binder = Clacky::Channel::Adapters::Qq::QrBinder.new
        result = binder.poll(task_id)

        case result[:status]
        when Clacky::Channel::Adapters::Qq::QrBinder::STATUS_PENDING, Clacky::Channel::Adapters::Qq::QrBinder::STATUS_NONE
          json_response(res, 200, { ok: true, status: "pending" })
        when Clacky::Channel::Adapters::Qq::QrBinder::STATUS_EXPIRED
          qr_bind_store.delete(task_id)
          json_response(res, 200, { ok: true, status: "expired" })
        when Clacky::Channel::Adapters::Qq::QrBinder::STATUS_COMPLETED
          creds = binder.extract_credentials(
            bot_app_id: result[:bot_app_id],
            encrypt_secret: result[:encrypt_secret],
            user_openid: result[:user_openid],
            key: stored["key"]
          )
          persist_qq_qr_credentials(creds, stored["instance_id"])
          qr_bind_store.delete(task_id)
          json_response(res, 200, { ok: true, status: "completed", app_id: creds[:app_id], instance_id: stored["instance_id"].to_s })
        else
          json_response(res, 200, { ok: true, status: "pending" })
        end
      rescue StandardError => e
        json_response(res, 502, { ok: false, error: e.message })
      end

      # Persist scanned QQ credentials and ensure the scanning user can talk
      # to the bot (merged with that instance's existing whitelist).
      def persist_qq_qr_credentials(creds, instance_id = nil)
        config = Clacky::ChannelConfig.load
        existing = config.platform_config(:qq, instance_id) || {}
        whitelist = Array(existing[:allowed_users]).map(&:to_s)
        whitelist << creds[:user_openid] unless creds[:user_openid].to_s.empty?

        resolved_id = config.set_platform(
          :qq,
          instance_id: instance_id,
          app_id: creds[:app_id],
          app_secret: creds[:app_secret],
          allowed_users: whitelist.uniq
        )
        config.save
        @channel_manager.reload_platform(:qq, config, resolved_id)
      end

      # POST /api/channels/wecom/qr/start
      # Fetches a WeCom QR code. The scode stays server-side; the client only
      # receives a random task id and the auth URL to render.
      def api_wecom_qr_start(req, res)
        instance_id = parse_json_body(req)["instance_id"].to_s.strip
        binder = Clacky::Channel::Adapters::Wecom::QrBinder.new
        task   = binder.create_task
        task_id = SecureRandom.hex(16)
        qr_bind_store[task_id] = { "scode" => task[:scode], "instance_id" => instance_id, "created_at" => Time.now.to_i }
        prune_qr_bind_store

        json_response(res, 200, {
          ok: true,
          task_id: task_id,
          auth_url: task[:auth_url],
          expires_in: Clacky::Channel::Adapters::Wecom::QrBinder::EXPIRES_IN,
          instance_id: instance_id
        })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # POST /api/channels/wecom/qr/poll
      # Body: { task_id }. On success, persists the scanned bot credentials and
      # hot-reloads WeCom. The scan result can only be read once, so the task
      # is dropped before saving; the credentials never leave the server.
      def api_wecom_qr_poll(req, res)
        task_id = parse_json_body(req)["task_id"].to_s
        stored  = qr_bind_store[task_id]
        return json_response(res, 422, { ok: false, error: "bind session not found or expired, please restart" }) if stored.nil?

        binder = Clacky::Channel::Adapters::Wecom::QrBinder.new
        result = binder.poll(stored["scode"], created_at: stored["created_at"])

        case result[:status]
        when Clacky::Channel::Adapters::Wecom::QrBinder::STATUS_PENDING
          json_response(res, 200, { ok: true, status: "pending" })
        when Clacky::Channel::Adapters::Wecom::QrBinder::STATUS_EXPIRED
          qr_bind_store.delete(task_id)
          json_response(res, 200, { ok: true, status: "expired" })
        when Clacky::Channel::Adapters::Wecom::QrBinder::STATUS_SUCCESS
          qr_bind_store.delete(task_id)
          persist_wecom_qr_credentials(result, stored["instance_id"])
          json_response(res, 200, { ok: true, status: "completed", instance_id: stored["instance_id"].to_s })
        end
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # Persist scanned WeCom bot credentials and hot-reload WeCom.
      def persist_wecom_qr_credentials(creds, instance_id = nil)
        config = Clacky::ChannelConfig.load
        resolved_id = config.set_platform(
          :wecom,
          instance_id: instance_id,
          bot_id: creds[:bot_id],
          secret: creds[:secret]
        )
        config.save
        @channel_manager.reload_platform(:wecom, config, resolved_id)
      end

      def qr_bind_store
        @qr_bind_store ||= {}
        @qr_bind_store
      end

      # Drop bind sessions older than 10 minutes so the in-memory map cannot
      # grow without bound.
      def prune_qr_bind_store
        cutoff = Time.now.to_i - 600
        qr_bind_store.delete_if { |_, v| v["created_at"].to_i < cutoff }
      end

      # DELETE /api/channels/:platform
      # DELETE /api/channels/:platform/instances/:id
      # Removes the instance from channels.yml and stops its adapter.
      # Without an instance id the whole platform entry is removed.
      def api_delete_channel(platform, res, instance_id = nil)
        platform = platform.to_sym
        config   = Clacky::ChannelConfig.load
        removed  = config.remove_platform(platform, instance_id)
        return json_response(res, 404, { ok: false, error: "instance not found" }) unless removed

        config.save

        @channel_manager.reload_platform(platform, config, instance_id)

        json_response(res, 200, { ok: true, instance_id: instance_id })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # PATCH /api/channels/:platform/instances/:id
      # Body: { name: "..." }
      # Renames an instance. Only the display name changes — the id stays put
      # because channel bindings and thread names are keyed on it, and no
      # adapter needs to restart for a label change.
      def api_rename_channel(platform, instance_id, req, res)
        platform = platform.to_sym
        name     = parse_json_body(req)["name"].to_s.strip

        if name.empty?
          json_response(res, 422, { ok: false, error: "name is required" })
          return
        end
        if name.length > MAX_INSTANCE_NAME_LENGTH
          json_response(res, 422, { ok: false, error: "name is too long (max #{MAX_INSTANCE_NAME_LENGTH} characters)" })
          return
        end

        config = Clacky::ChannelConfig.load
        unless config.rename_instance(platform, instance_id, name)
          json_response(res, 422, { ok: false, error: "instance not found" })
          return
        end

        config.save
        # Keep a running adapter's display name in sync: channel sessions are
        # titled with it, so a rename must take effect without an adapter restart.
        adapter = @channel_manager.adapter_for(platform, instance_id)
        adapter.instance_name = name if adapter
        json_response(res, 200, { ok: true, instance_id: instance_id, name: name })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # PATCH /api/channels/status_messages
      # Body: { status_messages: true|false }
      # Global toggle for process-status messages ("Thinking...", "Done"
      # summary) across all IM channels.
      # Hot-applies without restarting adapters.
      def api_channel_status_messages(req, res)
        enabled = parse_json_body(req)["status_messages"] == true
        config  = Clacky::ChannelConfig.load

        config.set_status_messages(enabled)
        config.save
        @channel_manager.update_config(config)

        json_response(res, 200, { ok: true, status_messages: config.status_messages_enabled? })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # PATCH /api/channels/process_messages
      # Body: { process_messages: true|false }
      # Global toggle for tool-call process messages (interim narration and
      # file/shell previews) across all IM channels.
      # Hot-applies without restarting adapters.
      def api_channel_process_messages(req, res)
        enabled = parse_json_body(req)["process_messages"] == true
        config  = Clacky::ChannelConfig.load

        config.set_process_messages(enabled)
        config.save
        @channel_manager.update_config(config)

        json_response(res, 200, { ok: true, process_messages: config.process_messages_enabled? })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # PATCH /api/channels/progress_cards
      # Body: { progress_cards: true|false }
      # Global toggle for live-updating progress cards on platforms that
      # support them. Hot-applies from the next task without restarting adapters.
      def api_channel_progress_cards(req, res)
        enabled = parse_json_body(req)["progress_cards"] == true
        config  = Clacky::ChannelConfig.load

        config.set_progress_cards(enabled)
        config.save
        @channel_manager.update_config(config)

        json_response(res, 200, { ok: true, progress_cards: config.progress_cards_enabled? })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # PATCH /api/channels/:platform/enabled
      # Body: { enabled: true|false, instance_id?: "..." }
      # Toggles an instance on/off without touching credentials. Without an
      # instance_id the default (first) instance is toggled.
      # Enabling requires the instance to already be configured.
      def api_toggle_channel(platform, req, res)
        platform = platform.to_sym
        body     = parse_json_body(req)
        enabled  = body["enabled"] == true

        config = Clacky::ChannelConfig.load
        instance_id = body["instance_id"].to_s.strip
        instance_id = config.instances(platform).first&.fetch("id", nil) if instance_id.empty?

        unless instance_id && config.instance(platform, instance_id)
          json_response(res, 422, { ok: false, error: "Platform is not configured yet" })
          return
        end

        if enabled
          config.enable_platform(platform, instance_id)
        else
          config.disable_platform(platform, instance_id)
        end

        config.save
        @channel_manager.reload_platform(platform, config, instance_id)

        json_response(res, 200, { ok: true, instance_id: instance_id, enabled: config.enabled?(platform, instance_id) })
      rescue StandardError => e
        json_response(res, 422, { ok: false, error: e.message })
      end

      # POST /api/channels/:platform/test
      # Body: { fields... }  (credentials to test — NOT saved)
      # Tests connectivity using the provided credentials without persisting.
      def api_test_channel(platform, req, res)
        platform = platform.to_sym
        body     = parse_json_body(req)
        fields   = body.transform_keys(&:to_sym).reject { |k, _| k == :platform }

        klass = Clacky::Channel::Adapters.find(platform)
        unless klass
          json_response(res, 404, { ok: false, error: "Unknown platform: #{platform}" })
          return
        end

        result = klass.test_connection(fields)
        json_response(res, 200, result)
      rescue StandardError => e
        json_response(res, 200, { ok: false, error: e.message })
      end

      # Instance ids are used in channel binding keys and thread names, so keep
      # them to a small, predictable character set.
      private def valid_instance_id?(id)
        id.to_s.match?(/\A[A-Za-z0-9][A-Za-z0-9_-]{0,39}\z/)
      end

      # Display names only ever appear in the WebUI row title, so the limit is
      # about staying readable on one line rather than storage.
      MAX_INSTANCE_NAME_LENGTH = 40

      # Returns non-secret fields for a platform instance (masked secrets).
      private def platform_safe_fields(platform, config, instance_id = nil)
        raw = config.instance(platform, instance_id) || {}
        case platform.to_sym
        when :feishu
          {
            app_id:        raw["app_id"] || "",
            domain:        raw["domain"] || Clacky::Channel::Adapters::Feishu::DEFAULT_DOMAIN,
            allowed_users: raw["allowed_users"] || [],
            blocked_users: raw["blocked_users"] || []
          }
        when :wecom
          {
            bot_id: raw["bot_id"] || ""
          }
        when :weixin
          {
            base_url:          raw["base_url"] || Clacky::Channel::Adapters::Weixin::ApiClient::DEFAULT_BASE_URL,
            allowed_users:     raw["allowed_users"] || [],
            has_token:         !raw["token"].to_s.strip.empty?,
            token_updated_at:  raw["token_updated_at"]  # Unix timestamp, nil if never set
          }
        when :discord
          {
            allowed_users:    raw["allowed_users"] || [],
            has_token:        !raw["bot_token"].to_s.strip.empty?,
            token_updated_at: raw["token_updated_at"]
          }
        when :telegram
          {
            base_url:      raw["base_url"] || Clacky::Channel::Adapters::Telegram::ApiClient::DEFAULT_BASE_URL,
            parse_mode:    raw.key?("parse_mode") ? raw["parse_mode"] : "Markdown",
            allowed_users: raw["allowed_users"] || [],
            has_token:     !raw["bot_token"].to_s.strip.empty?
          }
        when :dingtalk
          {
            client_id:     raw["client_id"] || "",
            allowed_users: raw["allowed_users"] || []
          }
        when :qq
          {
            app_id:         raw["app_id"] || "",
            base_url:       raw["base_url"] || Clacky::Channel::Adapters::Qq::ApiClient::DEFAULT_BASE_URL,
            sandbox:        raw["sandbox"] == true,
            intents:        (raw["intents"] || Clacky::Channel::Adapters::Qq::Adapter::DEFAULT_INTENTS).to_i,
            allowed_users:  raw["allowed_users"] || [],
            has_secret:     !raw["app_secret"].to_s.strip.empty?,
            secret_updated_at: raw["secret_updated_at"]
          }
        else
          {}
        end
      end

      # Returns a mock brand skills list for use in brand-test mode.
      # Simulates two skills — one installed, one pending update, one not installed.
      private def mock_brand_skills(brand)
        installed = brand.installed_brand_skills
        mock_skills = [
          {
            "id"          => 1,
            "name"        => "code-review-bot",
            "description" => "Automated AI code review with inline suggestions.",
            "visibility"  => "private",
            "version"     => "1.2.0",
            "emoji"       => "🔍",
            "latest_version" => {
              "version"      => "1.2.0",
              "checksum"     => "deadbeef" * 8,
              "release_notes" => "Improved Python and Ruby support.",
              "published_at" => "2026-02-15T00:00:00Z",
              "download_url" => nil  # nil = no actual download in mock mode
            }
          },
          {
            "id"          => 2,
            "name"        => "deploy-assistant",
            "description" => "One-command deployment for Rails / Node / Docker projects.",
            "visibility"  => "private",
            "version"     => "2.0.1",
            "emoji"       => "🚀",
            "latest_version" => {
              "version"      => "2.0.1",
              "checksum"     => "cafebabe" * 8,
              "release_notes" => "Added Railway and Fly.io support.",
              "published_at" => "2026-03-01T00:00:00Z",
              "download_url" => nil
            }
          },
          {
            "id"          => 3,
            "name"        => "test-runner",
            "description" => "Run your test suite and summarize failures with AI insights.",
            "visibility"  => "private",
            "version"     => "1.0.0",
            "emoji"       => "🧪",
            "latest_version" => {
              "version"      => "1.1.0",
              "checksum"     => "0badf00d" * 8,
              "release_notes" => "RSpec and Minitest support, parallel runs.",
              "published_at" => "2026-03-05T00:00:00Z",
              "download_url" => nil
            }
          }
        ].map do |skill|
          name     = skill["name"]
          local    = installed[name]
          latest_v = (skill["latest_version"] || {})["version"]
          skill.merge(
            "installed_version" => local ? local["version"] : nil,
            "needs_update"      => local ? Clacky::BrandConfig.version_older?(local["version"], latest_v) : false
          )
        end

        {
          success:    true,
          skills:     mock_skills,
          expires_at: (Time.now.utc + 365 * 86_400).iso8601
        }
      end


      # ── Cron-Tasks API ───────────────────────────────────────────────────────
      # Unified API that manages task file + schedule as a single resource.

      # GET /api/cron-tasks
      def api_list_cron_tasks(res)
        json_response(res, 200, { cron_tasks: @scheduler.list_cron_tasks })
      end

      # POST /api/cron-tasks — create task file + schedule in one step
      # Body: { name, title?, content, cron, enabled? }
      def api_create_cron_task(req, res)
        body    = parse_json_body(req)
        name    = body["name"].to_s.strip
        title   = body["title"].to_s.strip
        content = body["content"].to_s
        cron    = body["cron"].to_s.strip
        enabled = body.key?("enabled") ? body["enabled"] : true

        return json_response(res, 422, { error: "name is required" })    if name.empty?
        return json_response(res, 422, { error: "content is required" }) if content.empty?
        return json_response(res, 422, { error: "cron is required" })    if cron.empty?

        fields = cron.strip.split(/\s+/)
        unless fields.size == 5
          return json_response(res, 422, { error: "cron must have 5 fields (min hour dom month dow)" })
        end

        target = nil
        if body.key?("owner_session_id")
          owner_id = body["owner_session_id"].to_s.strip
          return json_response(res, 422, { error: "owner_session_id is required for secretary plans" }) if owner_id.empty?
          target = @work_service.schedule_target(owner_id, title: title.empty? ? name : title)
        end
        @scheduler.create_cron_task(name: name, content: content, cron: cron, enabled: enabled,
                                    target: target, title: title.empty? ? nil : title)
        json_response(res, 201, { ok: true, name: name })
      rescue ArgumentError => e
        json_response(res, 422, { error: e.message })
      end

      # PATCH /api/cron-tasks/:name — update content and/or cron/enabled/title
      # Body: { content?, cron?, enabled?, title? }
      def api_update_cron_task(name, req, res)
        body    = parse_json_body(req)
        content = body["content"]
        cron    = body["cron"]&.to_s&.strip
        enabled = body["enabled"]
        title   = body.key?("title") ? body["title"].to_s.strip : nil

        if cron && cron.split(/\s+/).size != 5
          return json_response(res, 422, { error: "cron must have 5 fields (min hour dom month dow)" })
        end

        @scheduler.update_cron_task(name, content: content, cron: cron, enabled: enabled, title: title)
        json_response(res, 200, { ok: true, name: name })
      rescue ArgumentError => e
        json_response(res, 422, { error: e.message })
      rescue => e
        json_response(res, 404, { error: e.message })
      end

      # DELETE /api/cron-tasks/:name — remove task file + schedule
      def api_delete_cron_task(name, res)
        if @scheduler.delete_cron_task(name)
          json_response(res, 200, { ok: true })
        else
          json_response(res, 404, { error: "Cron task not found: #{name}" })
        end
      end

      # GET /api/cron-runs?task=&q=
      def api_list_cron_runs(req, res)
        runs = @scheduler.list_runs(task: req.query["task"].to_s, q: req.query["q"].to_s)
        json_response(res, 200, { runs: runs })
      end

      # DELETE /api/cron-runs/:id
      def api_delete_cron_run(id, res)
        if @scheduler.delete_run(id)
          json_response(res, 200, { ok: true })
        else
          json_response(res, 404, { error: "Run not found: #{id}" })
        end
      end

      # POST /api/cron-tasks/:name/run — execute immediately
      def api_run_cron_task(name, res)
        unless @scheduler.list_tasks.include?(name)
          return json_response(res, 404, { error: "Cron task not found: #{name}" })
        end

        schedule = @scheduler.schedules.find { |plan| plan["task"] == name }
        if schedule && schedule["target"]
          card = @work_service.dispatch_schedule(schedule, @scheduler.read_task(name), Time.now)
          return json_response(res, 409, { error: "Previous work is unfinished or its owner is unavailable" }) unless card
          return json_response(res, 202, { ok: true, session: @registry.session_summary(card["session_id"]) })
        end

        prompt       = @scheduler.read_task(name)
        label        = schedule && !schedule["title"].to_s.empty? ? schedule["title"] : name
        session_name = "▶ #{label} #{Time.now.strftime("%H:%M")}"
        working_dir  = File.expand_path("~/clacky_workspace")
        FileUtils.mkdir_p(working_dir)

        # Same as scheduled runs: cron sessions always use the general agent.
        session_id = build_session(name: session_name, working_dir: working_dir, permission_mode: :auto_approve,
                                   profile: Clacky::AgentConfig::DEFAULT_AGENT)
        @registry.update(session_id, pending_task: prompt, pending_working_dir: working_dir,
                                   pending_display_message: label, pending_cron_task: name)
        broadcast_session_update(session_id, created: true)

        json_response(res, 202, { ok: true, session: @registry.session_summary(session_id) })
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      # ── Skills API ────────────────────────────────────────────────────────────

      # GET /api/skills — list all loaded skills with metadata
      def api_list_skills(res)
        @skill_loader.load_all  # refresh from disk on each request
        upload_meta = Clacky::BrandConfig.load_upload_meta
        shadowed    = @skill_loader.shadowed_by_local

        skills = @skill_loader.all_skills.reject(&:brand_skill).reject do |skill|
          # Third-party extension skills (installed/local) are managed from the
          # extension panel, not the skills panel.
          @skill_loader.loaded_from[skill.identifier] == :extension
        end.reject do |skill|
          # Agent-internal skills (recall-memory, meeting-summarizer) are never
          # user-triggered, so this panel has no action to offer for them.
          !skill.user_invocable?
        end.map do |skill|
          source = @skill_loader.loaded_from[skill.identifier]
          meta   = upload_meta[skill.identifier] || {}

          # Compute local modification time of SKILL.md for "has local changes" indicator
          skill_md_path = File.join(skill.directory.to_s, "SKILL.md")
          local_modified_at = File.exist?(skill_md_path) ? File.mtime(skill_md_path).utc.iso8601 : nil

          entry = {
            name:              skill.identifier,
            name_zh:           skill.name_zh,
            description:       skill.context_description,
            description_zh:    skill.description_zh,
            source:            source,
            always_show:       skill.always_show,
            agents:            skill.agents_scope,
            enabled:           !skill.disabled?,
            invalid:           skill.invalid?,
            warnings:          skill.warnings,
            platform_version:  meta["platform_version"],
            uploaded_at:       meta["uploaded_at"],
            local_modified_at: local_modified_at,
            # true when this local skill is shadowing a same-named brand skill
            shadowing_brand:   shadowed.key?(skill.identifier)
          }
          entry[:invalid_reason] = skill.invalid_reason if skill.invalid?
          entry
        end
        json_response(res, 200, { skills: skills })
      end

      # GET /api/agents — list all available agent profiles (default + user override + ext).
      # Each entry carries { id, title, title_zh, description, description_zh,
      # source, order, layer, author }. Extensions can supply title_zh /
      # description_zh / author in their ext.yml so the New Session cards read
      # naturally and credit their author. Third-party extension agents are
      # ordered by most-recently-used (derived from session history) so the
      # ones the user actually uses float to the front of that group.
      def api_list_agents(res)
        recency = agent_last_used_recency
        agents = Clacky::AgentProfile.all(recency: recency)
        json_response(res, 200, { agents: agents, default_agent: resolved_default_agent(agents) })
      end

      # Ids that may be chosen as the default agent: installed and not hidden.
      private def selectable_agent_ids(agents = Clacky::AgentProfile.all)
        agents.reject { |a| a[:hidden] }.map { |a| a[:id] }
      end

      # The configured default agent, or "general" when it was uninstalled,
      # hidden, or never set — a stale value must never block session creation.
      private def resolved_default_agent(agents = nil)
        id = @agent_config.default_agent.to_s
        return Clacky::AgentConfig::DEFAULT_AGENT if id.empty? || id == Clacky::AgentConfig::DEFAULT_AGENT
        selectable_agent_ids(agents || Clacky::AgentProfile.all).include?(id) ? id : Clacky::AgentConfig::DEFAULT_AGENT
      rescue StandardError
        Clacky::AgentConfig::DEFAULT_AGENT
      end

      # Map agent_profile id => most recent session's updated_at (epoch seconds),
      # scanning every session on disk. Used to rank extension agent cards by
      # recent usage instead of a static declared `order`.
      private def agent_last_used_recency
        recency = {}
        @session_manager.all_sessions.each do |s|
          id = (s[:agent_profile] || "general").to_s
          ts = s[:updated_at] || s[:created_at]
          next unless ts
          epoch = Time.parse(ts.to_s).to_i rescue next
          recency[id] = epoch if epoch > (recency[id] || 0)
        end
        recency
      end

      # GET /api/sessions/:id/skills — list user-invocable skills for a session,
      # filtered by the session's agent profile. Used by the frontend slash-command
      # autocomplete so only skills valid for the current profile are suggested.
      def api_session_skills(session_id, res)
        unless @registry.ensure(session_id)
          json_response(res, 404, { error: "Session not found" })
          return
        end
        session = @registry.get(session_id)
        unless session
          json_response(res, 404, { error: "Session not found" })
          return
        end

        agent = session[:agent]
        unless agent
          json_response(res, 404, { error: "Agent not found" })
          return
        end

        agent.skill_loader.load_all
        skills = agent.skill_loader.user_invocable_skills(agent.agent_profile)

        loader      = agent.skill_loader
        loaded_from = loader.loaded_from

                  skill_data = skills.map do |skill|
          source_type = loaded_from[skill.identifier]
          {
            name:           skill.identifier,
            name_zh:        skill.name_zh,
            description:    skill.description || skill.context_description,
            description_zh: skill.description_zh,
            encrypted:      skill.encrypted?,
            source_type:    source_type,
            always_show:    skill.always_show
          }
        end

        json_response(res, 200, { skills: skill_data })
      end

      # GET /api/agents/:id/skills — like api_session_skills but keyed on an
      # agent id rather than a live session. Used by the New Session page so the
      # first-message composer can offer slash-command autocomplete before a
      # session exists.
      def api_agent_skills(agent_id, res)
        profile = begin
          Clacky::AgentProfile.load(agent_id)
        rescue StandardError
          nil
        end

        @skill_loader.load_all
        skills = @skill_loader.user_invocable_skills(profile)

        loaded_from = @skill_loader.loaded_from
        skill_data = skills.map do |skill|
          {
            name:           skill.identifier,
            name_zh:        skill.name_zh,
            description:    skill.description || skill.context_description,
            description_zh: skill.description_zh,
            encrypted:      skill.encrypted?,
            source_type:    loaded_from[skill.identifier],
            always_show:    skill.always_show
          }
        end

        json_response(res, 200, { skills: skill_data })
      end
      # working_dir. action ∈ status|diff|log|branches. diff accepts ?file=,
      # log accepts ?limit=.
      def api_session_git(session_id, action, req, res)
        dir = git_session_dir(session_id, res)
        return unless dir

        unless Clacky::Server::GitPanel.repo?(dir)
          return json_response(res, 200, { repo: false })
        end

        query = URI.decode_www_form(req.query_string.to_s).to_h
        case action
        when "status"
          json_response(res, 200, { repo: true }.merge(Clacky::Server::GitPanel.status(dir)))
        when "diff"
          json_response(res, 200, { repo: true, diff: Clacky::Server::GitPanel.diff(
            dir, file: query["file"], context: query["context"],
            scope: query["scope"], base: query["base"], target: query["target"]
          ) })
        when "review"
          if query["scope"].to_s == "lastTurn"
            json_response(res, 200, Clacky::Server::GitPanel.last_turn_review(git_session_agent(session_id)))
          else
            json_response(res, 200, Clacky::Server::GitPanel.review(
              dir, scope: query["scope"], base: query["base"], target: query["target"]
            ))
          end
        when "log"
          json_response(res, 200, { repo: true, commits: Clacky::Server::GitPanel.log(
            dir, limit: query["limit"] || 50, unpushed: query["unpushed"].to_s == "1"
          ) })
        when "branches"
          json_response(res, 200, { repo: true, branches: Clacky::Server::GitPanel.branches(dir) })
        else
          json_response(res, 404, { error: "Unknown git action" })
        end
      end

      # POST /api/sessions/:id/git/restore - body: { file: }.
      # Discards uncommitted changes to one file, back to its HEAD state.
      def api_session_git_restore(session_id, req, res)
        dir = git_session_dir(session_id, res)
        return unless dir

        unless Clacky::Server::GitPanel.repo?(dir)
          return json_response(res, 400, { error: "Not a git repository" })
        end

        body = parse_json_body(req)
        result = Clacky::Server::GitPanel.restore(dir, file: body["file"])
        if result[:ok]
          json_response(res, 200, result)
        else
          json_response(res, 422, { error: result[:error] })
        end
      end

      # GET /api/sessions/:id/time_machine - task history for the Time Machine
      # panel. Mirrors the CLI menu: each entry carries id, summary, status
      # (current/past/undone) and whether it branches.
      def api_session_time_machine(session_id, res)
        agent = time_machine_agent(session_id, res)
        return unless agent

        history = agent.get_task_history(limit: 20)
        json_response(res, 200, { tasks: history })
      end

      # POST /api/sessions/:id/time_machine/switch — body: { task_id: }.
      # Restores the working tree to the end-of-task state of task_id.
      def api_session_time_machine_switch(session_id, req, res)
        agent = time_machine_agent(session_id, res)
        return unless agent

        body = parse_json_body(req)
        task_id = body["task_id"].to_i
        result = agent.switch_to_task(task_id)
        if result[:success]
          @session_manager.save(agent.to_session_data(status: :success, updated_at: Time.now))
          broadcast_session_update(session_id)
          json_response(res, 200, { ok: true, message: result[:message], task_id: result[:task_id] })
        else
          json_response(res, 422, { ok: false, error: result[:message] })
        end
      end

      # GET /api/sessions/:id/time_machine/:task_id/diff
      # Without ?path: returns the file list this task touched.
      # With ?path=<rel>: returns the unified diff of that file.
      def api_session_time_machine_diff(session_id, task_id, req, res)
        agent = time_machine_agent(session_id, res)
        return unless agent

        rel = req.query["path"].to_s
        if rel.empty?
          json_response(res, 200, { ok: true, task_id: task_id, files: agent.task_diff_files(task_id) })
        else
          diff = agent.task_file_diff(task_id, rel)
          if diff.nil?
            json_response(res, 404, { ok: false, error: "No diff for #{rel}" })
          else
            json_response(res, 200, { ok: true, task_id: task_id }.merge(diff))
          end
        end
      end

      # GET /api/sessions/:id/time_machine/:task_id/restore_preview
      # Returns the file-level effect of switching back to this task without
      # actually performing the switch. Lets the UI render an honest
      # confirmation listing the files that would be overwritten/created/deleted.
      def api_session_time_machine_restore_preview(session_id, task_id, res)
        agent = time_machine_agent(session_id, res)
        return unless agent

        changes = agent.preview_restore_to_task(task_id)
        json_response(res, 200, { ok: true, task_id: task_id, changes: changes })
      end

      # Resolve a session's agent for time-machine ops; writes the error
      # response and returns nil on failure.
      private def time_machine_agent(session_id, res)
        unless @registry.ensure(session_id)
          json_response(res, 404, { error: "Session not found" })
          return nil
        end
        session = @registry.get(session_id)
        agent   = session && session[:agent]
        unless agent
          json_response(res, 404, { error: "Session not found" })
          return nil
        end
        agent
      end

      # Resolve a session's working_dir for git ops; writes the error response
      # and returns nil on any failure.
      private def git_session_dir(session_id, res)
        unless @registry.ensure(session_id)
          json_response(res, 404, { error: "Session not found" })
          return nil
        end
        agent = git_session_agent(session_id)
        unless agent
          json_response(res, 404, { error: "Session not found" })
          return nil
        end
        dir = File.expand_path(agent.working_dir.to_s)
        unless Dir.exist?(dir)
          json_response(res, 404, { error: "Working directory not found" })
          return nil
        end
        dir
      end

      private def git_session_agent(session_id)
        session = @registry.get(session_id)
        session && session[:agent]
      end
      # Lists one directory level inside the session's working_dir (lazy, per-layer).
      # Path traversal outside working_dir is rejected. Noisy dirs are hidden.
      IGNORED_FILE_ENTRIES = %w[.git .svn .hg node_modules .DS_Store .bundle vendor/bundle tmp .sass-cache].freeze

      def api_session_files(session_id, req, res)
        unless @registry.ensure(session_id)
          return json_response(res, 404, { error: "Session not found" })
        end
        session = @registry.get(session_id)
        agent   = session && session[:agent]
        return json_response(res, 404, { error: "Session not found" }) unless agent

        root = File.expand_path(agent.working_dir.to_s)
        unless Dir.exist?(root)
          # `code` lets the client tell "the folder was deleted" apart from any
          # other failure and explain it, instead of showing a generic error.
          return json_response(res, 404, { error: "Working directory not found", code: "working_dir_missing", path: root })
        end

        query = URI.decode_www_form(req.query_string.to_s).to_h
        rel = query["path"].to_s
        absolute_mode = query["absolute"] == "true"
        show_hidden = query["show_hidden"] == "true"

        # Absolute mode: allow browsing outside working directory (e.g., root "/")
        if absolute_mode
          rel = Utils::EnvironmentDetector.win_to_linux_path(rel)
          target = File.expand_path(rel.empty? ? "/" : rel)
          display_root = target
          # Normalize rel for API response
          rel = target
        else
          rel = rel.sub(%r{\A/+}, "").strip
          target = File.expand_path(File.join(root, rel))
          display_root = root

          # Reject traversal outside the working directory.
          unless target == root || target.start_with?("#{root}/")
            return json_response(res, 403, { error: "Path outside working directory" })
          end
        end

        unless Dir.exist?(target)
          return json_response(res, 404, { error: "Directory not found", code: "directory_missing" })
        end
        entries = Dir.children(target).reject do |name|
          IGNORED_FILE_ENTRIES.include?(name) || (!show_hidden && name.start_with?("."))
        end

        items = entries.filter_map do |name|
          full = File.join(target, name)
          is_dir = File.directory?(full)
          # Skip symlinks pointing outside the root, and anything unreadable.
          next unless File.exist?(full)
          {
            name:  name,
            # Root-level entries must NOT get a leading "/" — the client treats
            # slash-prefixed paths as absolute and passes them to file-action
            # verbatim, which then fails to find "<root>/<name>".
            path:  rel.empty? ? name : "#{rel}/#{name}".gsub(%r{/+}, "/"),
            type:  is_dir ? "dir" : "file",
            size:  is_dir ? nil : (File.size(full) rescue nil)
          }
        rescue StandardError
          nil
        end

        # Directories first, then files; both case-insensitive alphabetical.
        items.sort_by! { |it| [it[:type] == "dir" ? 0 : 1, it[:name].downcase] }

        json_response(res, 200, { root: display_root, path: rel, home: Dir.home, default: default_working_dir, entries: items, places: dir_picker_places })
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      # GET /api/dirs?path=<absolute-or-~-path>
      # Session-independent directory browser used by the New Session modal,
      # where no session (and thus no working_dir) exists yet. Always operates
      # in absolute mode. Lists directories only by default; pass files=true to
      # include files (used by the @ mention file picker on the new-session page).
      def api_browse_dirs(req, res)
        query = URI.decode_www_form(req.query_string.to_s).to_h
        rel   = query["path"].to_s.strip
        show_hidden = query["show_hidden"] == "true"
        include_files = query["files"] == "true"
        rel   = Dir.home if rel.empty?
        rel   = Utils::EnvironmentDetector.win_to_linux_path(rel)
        target = File.expand_path(rel.start_with?("~") ? rel.sub(/\A~/, Dir.home) : rel)
        requested_target = target

        # The requested directory may not exist yet (e.g. the default
        # ~/clacky_workspace before any session created it). Instead of 404,
        # walk up to the nearest existing ancestor so the picker stays usable.
        until Dir.exist?(target)
          parent = File.dirname(target)
          break if parent == target
          target = parent
        end
        return json_response(res, 404, { error: "Directory not found" }) unless Dir.exist?(target)

        entries = Dir.children(target).reject do |name|
          IGNORED_FILE_ENTRIES.include?(name) || (!show_hidden && name.start_with?("."))
        end
        items = entries.filter_map do |name|
          full = File.join(target, name)
          next unless File.exist?(full)
          is_dir = File.directory?(full)
          next if !include_files && !is_dir
          { name: name, path: full, type: is_dir ? "dir" : "file",
            size: is_dir ? nil : (File.size(full) rescue nil) }
        rescue StandardError
          nil
        end
        items.sort_by! { |it| [it[:type] == "dir" ? 0 : 1, it[:name].downcase] }

        json_response(res, 200, { root: target, path: target, parent: File.dirname(target), exact: target == requested_target, home: Dir.home, default: default_working_dir, entries: items, places: dir_picker_places })
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      # ── Directory mutation API used by the path picker ─────────────────
      # Validate a folder name supplied by the picker UI:
      # non-empty, no path separators, not "."/"..", short-ish.
      private def picker_valid_name?(name)
        return false if name.nil?
        return false if name.empty? || name.length > 255
        return false if name == "." || name == ".."
        # Reject path separators (forward slash and backslash).
        return false if name.match?(%r{[/\\]})
        true
      end

      # POST /api/dirs/mkdir
      # Body: { parent: "/abs/parent", name: "New Folder" }
      def api_dirs_mkdir(req, res)
        body   = parse_json_body(req)
        parent = Utils::EnvironmentDetector.win_to_linux_path(body["parent"].to_s)
        name   = body["name"].to_s.strip

        return json_response(res, 422, { error: "parent must be an absolute path" }) unless parent.start_with?("/")
        return json_response(res, 422, { error: "name is invalid" }) unless picker_valid_name?(name)

        parent = File.expand_path(parent)
        return json_response(res, 404, { error: "Parent directory not found" }) unless Dir.exist?(parent)

        target = File.join(parent, name)
        return json_response(res, 422, { error: "Already exists" }) if File.exist?(target)

        FileUtils.mkdir_p(target)
        json_response(res, 200, { ok: true, path: target, name: name })
      rescue StandardError => e
        json_response(res, 500, { error: e.message })
      end

      # NOTE: there is NO PATCH /api/dirs/rename endpoint.
      # Directory rename was intentionally removed from the picker —
      # too dangerous for a one-click UI affordance (renaming an in-use
      # workspace mid-session can break tasks, sessions, MCP configs, …).
      # Use the terminal for that.

      # NOTE: there is NO DELETE /api/dirs/delete endpoint.
      # Directory deletion was intentionally removed from the picker —
      # too dangerous for a one-click UI affordance, even with a trash
      # bucket fallback. Use the terminal (safe_rm) for that.

      # Body: { enabled: true/false }
      def api_toggle_skill(name, req, res)
        body    = parse_json_body(req)
        enabled = body["enabled"]

        if enabled.nil?
          json_response(res, 422, { error: "enabled field required" })
          return
        end

        skill = @skill_loader.toggle_skill(name, enabled: enabled)
        json_response(res, 200, { ok: true, name: skill.identifier, enabled: !skill.disabled? })
      rescue Clacky::AgentError => e
        json_response(res, 422, { error: e.message })
      end

      private def api_skill_content_get(name, res)
        @skill_loader.load_all
        skill = @skill_loader[name]
        return json_response(res, 404, { ok: false, error: "Skill not found: #{name}" }) unless skill

        skill_md = File.join(skill.directory.to_s, "SKILL.md")
        unless File.exist?(skill_md)
          return json_response(res, 404, { ok: false, error: "SKILL.md not found" })
        end

        raw = File.read(skill_md)
        frontmatter_match = raw.match(/\A---\n.*?\n---[ \t]*\n?/m)
        body = frontmatter_match ? raw[frontmatter_match.end(0)..].sub(/\A\n+/, "") : raw

        json_response(res, 200, {
          ok:      true,
          name:    skill.identifier,
          content: raw,
          path:    skill_md,
          frontmatter: skill.frontmatter || {},
          fields:  {
            name:           skill.identifier,
            name_zh:        skill.name_zh.to_s,
            description:    skill.description.to_s,
            description_zh: skill.description_zh.to_s,
            body:           body
          }
        })
      end

      private def api_skill_content_update(name, req, res)
        @skill_loader.load_all
        skill = @skill_loader[name]
        return json_response(res, 404, { ok: false, error: "Skill not found: #{name}" }) unless skill

        if skill.source_path.nil? || @skill_loader.loaded_from[skill.identifier] == :default
          return json_response(res, 403, { ok: false, error: "System skills cannot be edited" })
        end

        data     = parse_json_body(req)
        skill_md = File.join(skill.directory.to_s, "SKILL.md")
        unless File.exist?(skill_md)
          return json_response(res, 404, { ok: false, error: "SKILL.md not found" })
        end

        fields  = data["fields"]
        content = if fields.is_a?(Hash)
                    Clacky::Skill.update_frontmatter_fields(File.read(skill_md), fields)
                  else
                    data["content"].to_s
                  end

        File.write(skill_md, content)
        @skill_loader.load_all
        # `name` is the identifier (it doubles as the /command), so editing it
        # renames the skill while the directory keeps its old name. Report the
        # identifier the reloaded skill now has, so the UI can reopen it.
        renamed  = fields.is_a?(Hash) ? @skill_loader[fields["name"].to_s] : nil
        new_name = renamed ? renamed.identifier : skill.identifier
        json_response(res, 200, { ok: true, name: new_name })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      private def api_delete_skill(name, res)
        skill = @skill_loader[name]
        return json_response(res, 404, { error: "Skill not found: #{name}" }) unless skill

        FileUtils.rm_rf(skill.directory)
        json_response(res, 200, { ok: true })
      end

      # POST /api/my-skills/:name/publish
      # GET /api/creator/skills
      # Returns two separate groups:
      #   cloud_skills — published to the platform (with download_count)
      #   local_skills — local user skills not yet published, or published but with local changes
      # Local skills are always returned. Cloud listing needs a user license;
      # when absent we return licensed:false so the UI can explain that becoming
      # a creator is required to upload.
      private def api_creator_skills(res)
        brand    = Clacky::BrandConfig.load
        licensed = brand.user_licensed?

        @skill_loader.load_all
        upload_meta  = Clacky::BrandConfig.load_upload_meta
        shadowed     = @skill_loader.shadowed_by_local

        # Local user skills (exclude default/brand sources)
        local_skill_objects = @skill_loader.all_skills.reject(&:brand_skill).select do |skill|
          src = @skill_loader.loaded_from[skill.identifier]
          %i[global_clacky project_clacky global_claude project_claude].include?(src)
        end

        # Build local map: name → entry
        local_map = local_skill_objects.each_with_object({}) do |skill, h|
          meta = upload_meta[skill.identifier] || {}
          skill_md_path = File.join(skill.directory.to_s, "SKILL.md")
          local_modified_at = File.exist?(skill_md_path) ? File.mtime(skill_md_path).utc.iso8601 : nil
          h[skill.identifier] = {
            name:              skill.identifier,
            description:       skill.context_description,
            source:            @skill_loader.loaded_from[skill.identifier],
            enabled:           !skill.disabled?,
            platform_version:  meta["platform_version"],
            uploaded_at:       meta["uploaded_at"],
            local_modified_at: local_modified_at,
            shadowing_brand:   shadowed.key?(skill.identifier)
          }
        end

        # Fetch platform skills only when licensed (may still fail — we always
        # return local skills regardless).
        platform_result = licensed ? brand.fetch_my_skills! : { success: false, skills: [] }
        platform_skills = platform_result[:success] ? platform_result[:skills] : []

        # cloud_skills: everything that has been published to the platform
        # (annotated with local presence and change indicator)
        cloud_skills = platform_skills.map do |ps|
          name  = ps["name"].to_s
          local = local_map[name]
          # Has local changes if local SKILL.md mtime is newer than uploaded_at
          has_local_changes = if local && local[:local_modified_at] && local[:uploaded_at]
            Time.parse(local[:local_modified_at]) > Time.parse(local[:uploaded_at]) rescue false
          else
            false
          end
          {
            name:              name,
            description:       ps["description"],
            version:           ps["version"],
            download_count:    ps["download_count"] || 0,
            status:            ps["status"],
            local_present:     local_map.key?(name),
            has_local_changes: has_local_changes,
            uploaded_at:       ps["updated_at"],
            local_modified_at: local&.dig(:local_modified_at)
          }
        end.sort_by { |s| s[:name] }

        # local_skills: local user skills that have NOT been published yet
        # (uploaded_at nil means never published; skip if already in cloud)
        published_names = platform_skills.map { |ps| ps["name"].to_s }.to_set
        local_skills = local_map.values
          .reject { |e| published_names.include?(e[:name]) }
          .sort_by { |e| e[:name] }

        json_response(res, 200, {
          ok:                   true,
          licensed:             licensed,
          cloud_skills:         cloud_skills,
          local_skills:         local_skills,
          platform_fetch_error: platform_result[:success] ? nil : platform_result[:error]
        })
      end

      # GET /api/trash[?project=<path>]
      # Lists recently deleted files in the AI trash.
      #
      # The trash is organized by project_root; each project gets its own
      # hashed subdirectory under ~/.clacky/trash/ (see TrashDirectory).
      # Returns ALL projects' deletions by default, with a per-file
      # project_root field so the UI can group or filter.
      #
      # Optional ?project=<absolute-path> restricts to a single project.
      # Response:
      #   { ok: true,
      #     files: [ { original_path, deleted_at, file_size, file_type,
      #                project_root, project_name, trash_file } ],
      #     projects: [ { project_root, project_name, file_count, total_size } ],
      #     total_count, total_size }
      private def api_trash(req, res)
        query = URI.decode_www_form(req.query_string.to_s).to_h
        filter_project = query["project"].to_s.strip
        filter_project = nil if filter_project.empty?

        projects =
          if filter_project
            [{ project_root: File.expand_path(filter_project),
               project_name: File.basename(File.expand_path(filter_project)),
               trash_dir:    Clacky::TrashDirectory.new(filter_project).trash_dir }]
          else
            Clacky::TrashDirectory.all_projects
          end

        all_files    = []
        project_rows = []

        projects.each do |p|
          files = _trash_files_in(p[:trash_dir], p[:project_root])
          next if files.empty? && filter_project.nil?

          total_size = files.sum { |f| f[:file_size].to_i }
          project_rows << {
            project_root: p[:project_root],
            project_name: p[:project_name],
            file_count:   files.size,
            total_size:   total_size
          }

          files.each do |f|
            all_files << f.merge(
              project_root: p[:project_root],
              project_name: p[:project_name]
            )
          end
        end

        all_files.sort_by! { |f| f[:deleted_at].to_s }.reverse!

        json_response(res, 200, {
          ok:           true,
          files:        all_files,
          projects:     project_rows,
          total_count:  all_files.size,
          total_size:   all_files.sum { |f| f[:file_size].to_i }
        })
      end

      # POST /api/trash/restore
      # Body: { project_root: "...", original_path: "..." }
      # Restores a single file from trash back to its original location.
      # Refuses if the target already exists on disk.
      private def api_trash_restore(req, res)
        data           = parse_json_body(req)
        project_root   = data["project_root"].to_s.strip
        original_path  = data["original_path"].to_s.strip

        if project_root.empty? || original_path.empty?
          json_response(res, 400, { ok: false, error: "project_root and original_path are required" })
          return
        end

        tool   = Clacky::Tools::TrashManager.new
        result = tool.execute(action: "restore",
                              file_path: original_path,
                              working_dir: project_root)

        if result[:success]
          json_response(res, 200, { ok: true, restored_file: result[:restored_file], message: result[:message] })
        else
          json_response(res, 422, { ok: false, error: result[:message] })
        end
      end

      # DELETE /api/trash[?project=<path>][&days_old=<n>][&file=<original_path>]
      # Three modes:
      #   ?file=<original_path>&project=<root>  → permanently delete one file
      #   ?project=<root>[&days_old=0]          → empty that project's trash
      #   (no project, days_old required)       → empty ALL projects older than N days
      private def api_trash_delete(req, res)
        query         = URI.decode_www_form(req.query_string.to_s).to_h
        project_root  = query["project"].to_s.strip
        days_old      = query["days_old"].to_s.strip
        file_path     = query["file"].to_s.strip

        project_root = nil if project_root.empty?
        file_path    = nil if file_path.empty?

        # Mode 1: single-file permanent delete
        if file_path
          unless project_root
            json_response(res, 400, { ok: false, error: "project is required when file is given" })
            return
          end
          deleted = _trash_delete_single(project_root, file_path)
          if deleted
            json_response(res, 200, { ok: true, deleted_count: 1, freed_size: deleted[:file_size].to_i })
          else
            json_response(res, 404, { ok: false, error: "File not found in trash: #{file_path}" })
          end
          return
        end

        # Mode 2 & 3: bulk empty (optionally scoped to one project, optionally by age)
        days_i = days_old.empty? ? 0 : days_old.to_i
        tool   = Clacky::Tools::TrashManager.new

        targets =
          if project_root
            [project_root]
          else
            Clacky::TrashDirectory.all_projects.map { |p| p[:project_root] }
          end

        total_deleted = 0
        total_freed   = 0
        targets.each do |root|
          result = tool.execute(action: "empty", days_old: days_i, working_dir: root)
          next unless result[:success]
          total_deleted += result[:deleted_count].to_i
          total_freed   += result[:freed_size].to_i
        end

        json_response(res, 200, {
          ok:            true,
          deleted_count: total_deleted,
          freed_size:    total_freed,
          days_old:      days_i
        })
      end

      # ── Session trash endpoints ──────────────────────────────────────

      # GET /api/trash/sessions
      # Lists all soft-deleted sessions in the session trash directory.
      private def api_trash_sessions(_req, res)
        sessions = @session_manager.list_trash_sessions

        result = sessions.map do |s|
          {
            session_id:  s[:session_id],
            name:        s[:name] || s[:title] || s[:session_id],
            created_at:  s[:created_at],
            updated_at:  s[:updated_at],
            deleted_at:  s[:deleted_at],
            total_tasks: s.dig(:stats, :total_tasks) || 0,
            file_size:   s[:file_size] || 0,
            model:       s[:model],
            working_dir: s[:working_dir],
            source:      s[:source],
            project_id:  s[:project_id]
          }
        end

        total_size = result.sum { |s| s[:file_size] }

        json_response(res, 200, {
          ok:         true,
          sessions:   result,
          count:      result.size,
          total_size: total_size
        })
      end

      # POST /api/trash/sessions/restore
      # Body: { session_id: "..." }
      # Restores a soft-deleted session back to the active sessions list.
      private def api_trash_session_restore(req, res)
        data       = parse_json_body(req)
        session_id = data["session_id"].to_s.strip

        if session_id.empty?
          json_response(res, 400, { ok: false, error: "session_id is required" })
          return
        end

        unless @session_manager.restore_session(session_id)
          json_response(res, 404, { ok: false, error: "Session not found in trash: #{session_id}" })
          return
        end

        # If the session belonged to a project that no longer exists, clear
        # the stale project_id so it falls back to the regular session list.
        restored_data = @session_manager.load(session_id)
        if restored_data && restored_data[:project_id]
          unless @project_manager.find(restored_data[:project_id])
            @session_manager.save(restored_data.merge(project_id: nil))
          end
        end

        # Load the restored session into the registry so it behaves like any
        # other live session (status, agent, snapshot all available).
        @registry.ensure(session_id)
        session = @registry.session_summary(session_id)

        # Use broadcast_all because no client is subscribed to a session that
        # was just sitting in the trash — broadcast(session_id, …) would reach
        # zero recipients.
        broadcast_all(type: "session_restored", session: session)

        json_response(res, 200, { ok: true, session: session })
      end

      # DELETE /api/trash/sessions/:id
      # Permanently delete a single session from the trash.
      private def api_trash_session_delete_one(session_id, res)
        unless @session_manager.permanent_delete_trash_session(session_id)
          json_response(res, 404, { ok: false, error: "Session not found in trash: #{session_id}" })
          return
        end

        json_response(res, 200, { ok: true, session_id: session_id })
      end

      # POST /api/trash/sessions/delete
      # Body: { session_ids: ["...", ...] }
      # Bulk: permanently delete exactly these sessions. The caller decides the
      # scope (the page's filters live in the browser), so an empty list is
      # rejected rather than read as "everything".
      private def api_trash_sessions_delete(req, res)
        raw = parse_json_body(req)["session_ids"]
        ids = raw.is_a?(Array) ? raw.map { |id| id.to_s.strip }.reject(&:empty?) : []

        if ids.empty?
          json_response(res, 400, { ok: false, error: "session_ids is required" })
          return
        end

        deleted = @session_manager.permanent_delete_trash_sessions(ids)

        json_response(res, 200, { ok: true, deleted_count: deleted })
      end

      # ── Trash helpers (private) ─────────────────────────────────────
      # Reads all metadata sidecars in `trash_dir` and returns enriched
      # file records. Silently skips sidecars whose payload file has
      # already been purged from disk.
      private def _trash_files_in(trash_dir, project_root)
        return [] unless trash_dir && Dir.exist?(trash_dir)

        files = []
        Dir.glob(File.join(trash_dir, "*.metadata.json")).each do |meta_path|
          begin
            meta  = JSON.parse(File.read(meta_path))
            trash = meta_path.sub(/\.metadata\.json\z/, "")
            next unless File.exist?(trash)
            files << {
              original_path: meta["original_path"],
              deleted_at:    meta["deleted_at"],
              deleted_by:    meta["deleted_by"],
              file_size:     meta["file_size"].to_i,
              file_type:     meta["file_type"],
              file_mode:     meta["file_mode"],
              trash_file:    trash
            }
          rescue StandardError
            # Corrupt or partial metadata — skip.
          end
        end
        files
      end

      # Permanently deletes the single trash entry whose original_path
      # matches inside `project_root`'s trash. Returns the removed
      # metadata hash, or nil if not found.
      private def _trash_delete_single(project_root, original_path)
        trash_dir = Clacky::TrashDirectory.new(project_root).trash_dir
        expanded  = File.expand_path(original_path, project_root)
        entry     = _trash_files_in(trash_dir, project_root).find do |f|
          f[:original_path] == expanded
        end
        return nil unless entry

        File.delete(entry[:trash_file])                       if File.exist?(entry[:trash_file])
        File.delete("#{entry[:trash_file]}.metadata.json")    if File.exist?("#{entry[:trash_file]}.metadata.json")
        entry
      rescue StandardError
        nil
      end

      # ── Profile API (USER.md / SOUL.md) ──────────────────────────────
      #
      # User can override the built-in defaults by writing their own
      # ~/.clacky/agents/USER.md and ~/.clacky/agents/SOUL.md. These
      # endpoints let the Web UI read and edit those files.

      PROFILE_USER_AGENTS_DIR  = File.expand_path("~/.clacky/agents").freeze
      PROFILE_MAX_BYTES = 50_000  # Hard limit; prevents runaway content.

      # GET /api/profile
      # Returns { ok:, user: { path, content, is_default, name }, soul: { ... } }
      private def api_profile_get(res)
        user = _profile_read_file("USER.md")
        user[:name] = _user_name(user[:content])
        soul = _profile_read_file("SOUL.md")
        soul[:name] = _soul_name(soul[:content])
        json_response(res, 200, {
          ok:   true,
          user: user,
          soul: soul
        })
      end

      # PUT /api/profile
      # Body: { kind: "user"|"soul", content: "..." }
      # Writes the file to ~/.clacky/agents/<KIND>.md. Empty content
      # deletes the override so the built-in default is used again.
      private def api_profile_put(req, res)
        data    = parse_json_body(req)
        kind    = data["kind"].to_s.downcase
        content = data["content"].to_s

        filename = case kind
                   when "user" then "USER.md"
                   when "soul" then "SOUL.md"
                   else
                     json_response(res, 400, { ok: false, error: "kind must be 'user' or 'soul'" })
                     return
                   end

        if content.bytesize > PROFILE_MAX_BYTES
          json_response(res, 413, { ok: false, error: "Content too large (max #{PROFILE_MAX_BYTES} bytes)" })
          return
        end

        FileUtils.mkdir_p(PROFILE_USER_AGENTS_DIR)
        target = File.join(PROFILE_USER_AGENTS_DIR, filename)

        # Treat whitespace-only payload as "reset to built-in default":
        # delete the override file so AgentProfile falls back to default.
        if content.strip.empty?
          File.delete(target) if File.exist?(target)
          json_response(res, 200, { ok: true, reset: true, file: _profile_read_file(filename) })
          return
        end

        File.write(target, content)
        json_response(res, 200, { ok: true, file: _profile_read_file(filename) })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # Read a profile file — user override if present, else built-in default constant.
      # Returns { path:, content:, is_default:, writable: }.
      private def _profile_read_file(filename)
        user_path = File.join(PROFILE_USER_AGENTS_DIR, filename)

        if File.exist?(user_path) && !File.zero?(user_path)
          return {
            path:       user_path,
            content:    File.read(user_path),
            is_default: false
          }
        end

        default_content = case filename
                          when "SOUL.md" then Clacky::AgentProfile::DEFAULT_SOUL
                          when "USER.md" then Clacky::AgentProfile::DEFAULT_USER
                          else ""
                          end

        {
          path:       user_path,
          content:    default_content,
          is_default: true
        }
      rescue StandardError => e
        { path: "", content: "", is_default: true, error: e.message }
      end

      # Extracts the AI name from a SOUL.md heading ("# 老六 — Soul"). Returns
      # nil when the heading is absent (e.g. the built-in default soul).
      private def _soul_name(content)
        return nil if content.nil? || content.empty?
        m = content.match(/^#\s*(.+?)\s*[—–-]\s*Soul\s*$/i)
        return nil unless m
        name = m[1].to_s.strip
        name.empty? ? nil : name
      end

      USER_NAME_PLACEHOLDERS = ["", "未填写", "未提供", "暂无", "not provided", "n/a"].freeze

      # Extracts the user's name from a USER.md bullet ("- **姓名**: 大黄" or
      # "- **Name**: Eddie"). Returns nil when absent or left as a placeholder.
      private def _user_name(content)
        return nil if content.nil? || content.empty?
        m = content.match(/^(?:[-*]\s*)?(?:\*\*)?(?:姓名|Name)(?:\*\*)?\s*[:：]\s*(.+?)\s*$/i)
        return nil unless m
        name = m[1].gsub(/\A\*+|\*+\z/, "").strip
        USER_NAME_PLACEHOLDERS.include?(name.downcase) ? nil : name
      end

      # ── Memories API (~/.clacky/memories/*.md) ───────────────────────
      #
      # Long-term memories are plain Markdown files with YAML frontmatter
      # stored under ~/.clacky/memories/. These endpoints let the user
      # inspect, edit, create, and delete them from the Web UI.

      MEMORIES_DIR    = File.expand_path("~/.clacky/memories").freeze
      MEMORY_MAX_BYTES = 50_000

      # GET /api/memories
      # Returns { ok:, dir:, memories: [ { filename, topic, description, updated_at, size, preview } ] }
      # Sorted by file mtime descending — the same signal the agent sees, refreshed
      # by every write and by recall-memory's touch.
      private def api_memories_list(res)
        FileUtils.mkdir_p(MEMORIES_DIR)
        memories = Dir.glob(File.join(MEMORIES_DIR, "*.md")).map do |path|
          _memory_summary(path)
        end.compact

        memories.sort_by! { |m| m[:mtime].to_s }
        memories.reverse!

        json_response(res, 200, { ok: true, dir: MEMORIES_DIR, memories: memories })
      end

      # GET /api/memories/:filename
      # Returns { ok:, filename:, path:, content: }
      private def api_memories_get(filename, res)
        safe = _memory_safe_filename(filename)
        unless safe
          json_response(res, 400, { ok: false, error: "Invalid filename" })
          return
        end
        path = File.join(MEMORIES_DIR, safe)
        unless File.exist?(path)
          json_response(res, 404, { ok: false, error: "Memory not found" })
          return
        end
        json_response(res, 200, {
          ok:       true,
          filename: safe,
          path:     path,
          content:  File.read(path)
        })
      end

      # POST /api/memories
      # Body: { filename: "topic.md", content: "..." }
      # Create a new memory file. Refuses to overwrite existing.
      private def api_memories_create(req, res)
        data     = parse_json_body(req)
        filename = _memory_safe_filename(data["filename"].to_s)
        content  = data["content"].to_s

        unless filename
          json_response(res, 400, { ok: false, error: "Invalid filename (must end in .md, no path separators)" })
          return
        end
        if content.bytesize > MEMORY_MAX_BYTES
          json_response(res, 413, { ok: false, error: "Content too large (max #{MEMORY_MAX_BYTES} bytes)" })
          return
        end

        FileUtils.mkdir_p(MEMORIES_DIR)
        path = File.join(MEMORIES_DIR, filename)
        if File.exist?(path)
          json_response(res, 409, { ok: false, error: "Memory '#{filename}' already exists" })
          return
        end

        File.write(path, content)
        json_response(res, 201, { ok: true, memory: _memory_summary(path) })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # PUT /api/memories/:filename
      # Body: { content: "..." }
      private def api_memories_update(filename, req, res)
        safe = _memory_safe_filename(filename)
        unless safe
          json_response(res, 400, { ok: false, error: "Invalid filename" })
          return
        end
        data    = parse_json_body(req)
        content = data["content"].to_s
        if content.bytesize > MEMORY_MAX_BYTES
          json_response(res, 413, { ok: false, error: "Content too large (max #{MEMORY_MAX_BYTES} bytes)" })
          return
        end

        path = File.join(MEMORIES_DIR, safe)
        unless File.exist?(path)
          json_response(res, 404, { ok: false, error: "Memory not found" })
          return
        end

        File.write(path, content)
        json_response(res, 200, { ok: true, memory: _memory_summary(path) })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # DELETE /api/memories/:filename
      private def api_memories_delete(filename, res)
        safe = _memory_safe_filename(filename)
        unless safe
          json_response(res, 400, { ok: false, error: "Invalid filename" })
          return
        end
        path = File.join(MEMORIES_DIR, safe)
        unless File.exist?(path)
          json_response(res, 404, { ok: false, error: "Memory not found" })
          return
        end
        File.delete(path)
        json_response(res, 200, { ok: true, filename: safe })
      rescue StandardError => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # Returns nil if the filename is unsafe. Must end in .md, contain
      # no path separators or shell metacharacters, and be non-empty.
      private def _memory_safe_filename(name)
        s = name.to_s.strip
        return nil if s.empty?
        return nil if s.include?("/") || s.include?("\\")
        return nil if s.start_with?(".")
        return nil unless s.end_with?(".md")
        return nil unless s.match?(/\A[A-Za-z0-9._\-]+\z/)
        s
      end

      # Build a summary record for a memory file. Parses YAML frontmatter
      # if present; otherwise falls back to filename-derived topic.
      # Returns nil if the file can't be read.
      private def _memory_summary(path)
        content = File.read(path)
        stat    = File.stat(path)

        topic       = File.basename(path, ".md")
        description = ""
        updated_at  = stat.mtime.strftime("%Y-%m-%d")

        fm = Utils::Frontmatter.parse(content)
        topic       = fm["topic"].to_s       unless fm["topic"].to_s.strip.empty?
        description = fm["description"].to_s

        preview = content.sub(/\A---.*?---\s*\n/m, "").strip[0, 200]

        {
          filename:    File.basename(path),
          path:        path,
          topic:       topic,
          description: description,
          updated_at:  updated_at,
          size:        stat.size,
          mtime:       stat.mtime.iso8601,
          preview:     preview
        }
      rescue StandardError
        nil
      end

      # Auto-packages the named skill directory into a ZIP and uploads it to the
      # OpenClacky cloud. No file picker is required — the server finds the skill
      # directory, zips it, and streams the ZIP to the cloud API.
      #
      # Response: { ok: true, name: } on success, { ok: false, error: } on failure.
      private def api_publish_my_skill(name, req, res)
        brand = Clacky::BrandConfig.load

        unless brand.user_licensed?
          json_response(res, 403, { ok: false, error: "User license required to publish skills" })
          return
        end

        # Reload skills to ensure we have latest state
        @skill_loader.load_all
        skill = @skill_loader[name]

        unless skill
          json_response(res, 404, { ok: false, error: "Skill '#{name}' not found" })
          return
        end

        source = @skill_loader.loaded_from[name]
        # Only allow publishing user-owned custom skills.
        # :default  — built-in gem skills (lib/clacky/default_skills/)
        # :brand    — encrypted brand/system skills from ~/.clacky/brand_skills/ (cannot re-upload)
        if source == :default || source == :brand
          json_response(res, 422, { ok: false, error: "Built-in system skills cannot be published" })
          return
        end

        skill_dir = skill.directory.to_s

        unless Dir.exist?(skill_dir)
          json_response(res, 422, { ok: false, error: "Skill directory not found: #{skill_dir}" })
          return
        end

        # Parse ?force=true query parameter for overwrite (re-upload existing skill via PATCH)
        query = URI.decode_www_form(req.query_string.to_s).to_h
        force = query["force"] == "true"

        begin
          require "zip"
          require "tmpdir"

          # Build ZIP in memory / temp file
          tmp_dir  = Dir.mktmpdir("clacky_skill_publish_")
          zip_path = File.join(tmp_dir, "#{name}.zip")

          # Directories and file patterns to exclude from the published ZIP.
          # These are generated/binary files that would cause server-side errors
          # (e.g., Python .pyc files contain null bytes rejected by PostgreSQL).
          excluded_dirs     = %w[__pycache__ .git .svn node_modules .cache]
          excluded_patterns = /\.(pyc|rbc|class|o|so|dylib|dll|exe)$|\.DS_Store$|Thumbs\.db$/i

          Zip::OutputStream.open(zip_path) do |zos|
            Dir.glob("**/*", base: skill_dir).sort.each do |rel|
              full = File.join(skill_dir, rel)
              next if File.directory?(full)

              # Skip excluded directories anywhere in path
              path_parts = rel.split(File::SEPARATOR)
              next if path_parts.any? { |part| excluded_dirs.include?(part) }

              # Skip excluded file patterns (compiled bytecode, shared libs, OS files)
              next if rel.match?(excluded_patterns)

              entry_name = "#{name}/#{rel}"
              zos.put_next_entry(entry_name)
              zos.write(File.binread(full))
            end
          end

          zip_data = File.binread(zip_path)

          # Upload to cloud API as multipart (force=true uses PATCH for overwrite)
          result = brand.upload_skill!(name, zip_data, force: force)

          if result[:success]
            # Record the platform version returned by the server
            platform_version = result.dig(:skill, "version")
            Clacky::BrandConfig.record_upload!(name, platform_version) if platform_version
            json_response(res, 200, { ok: true, name: name, platform_version: platform_version })
          else
            # Pass already_exists flag so the frontend can offer an overwrite prompt
            json_response(res, 422, {
              ok:             false,
              error:          result[:error],
              already_exists: result[:already_exists] || false
            })
          end
        rescue StandardError, ScriptError => e
          json_response(res, 500, { ok: false, error: e.message })
        ensure
          FileUtils.rm_rf(tmp_dir) if tmp_dir && Dir.exist?(tmp_dir)
        end
      end

      # DELETE /api/my-skills/:name — take a published skill off the marketplace.
      # The local copy is untouched; the platform record is soft-deleted, so the
      # skill disappears from the creator listing and from other users' installs.
      private def api_unpublish_my_skill(name, res)
        brand = Clacky::BrandConfig.load

        unless brand.user_licensed?
          json_response(res, 403, { ok: false, error: "User license required to unpublish skills" })
          return
        end

        # No local-skill lookup here on purpose: a skill whose folder is already
        # gone must still be removable from the cloud.
        result = brand.delete_skill!(name)

        if result[:success]
          Clacky::BrandConfig.forget_upload!(name)
          json_response(res, 200, { ok: true, name: name })
        else
          json_response(res, 422, { ok: false, error: result[:error].to_s })
        end
      end

      # ── Config API ────────────────────────────────────────────────────────────

      # GET /api/config — return current model configurations
      def api_get_config(req, res)
        models = @agent_config.models.map.with_index do |m, i|
          # Provider is resolved (stored id → base_url → api_key hint) so the
          # model picker can label every row with the service it actually runs
          # through; provider_id alone is absent on most stored entries.
          provider_id  = @agent_config.provider_id_for(m)
          provider     = provider_id && Clacky::Providers.get(provider_id)
          subscription = subscription_row?(m)
          {
            id:                m["id"],   # Stable runtime id — use this for switching
            index:             i,
            model:             m["model"],
            base_url:          m["base_url"],
            api_key_masked:    mask_api_key(m["api_key"]),
            anthropic_format:  m["anthropic_format"] || false,
            api_format:        m["api_format"],
            provider_id:       m["provider_id"],
            provider_name:     provider && provider["name"],
            # Rows backed by a subscription login carry no real api_key; the
            # modal swaps the key field for the OAuth panel. The flag is
            # per-row, not per-provider: one provider can offer both a key
            # endpoint and a subscription endpoint.
            oauth:             subscription,
            oauth_connected:   subscription && !provider_id.nil? &&
                                 Clacky::OAuth::Registry.token_manager(provider_id).status[:connected],
            provider_name_key: provider && provider["name_key"],
            # Where the row's provider manages keys / billing — the picker
            # links to it from the per-row top-up shortcut.
            website_url:       provider && provider["website_url"],
            capabilities:      m["capabilities"],
            remark:            m["remark"],
            type:              m["type"],
            # Sub-model list for this row: the models of the provider its
            # endpoint belongs to (same rule the session status bar uses), so
            # the picker can offer the switcher on every row and not only on
            # the session's current one.
            sub_models:        provider_id ? Clacky::Providers.models(provider_id) : [],
            # Stops this model can actually distinguish. The picker hides its
            # reasoning control when the list is empty.
            reasoning_levels:   Clacky::ReasoningLevels.for_model(m["model"]),
            reasoning_off:      Clacky::ReasoningLevels.off_mode(m["model"])
          }
        end
        # Sidecar capability configs (media/ocr) and auto-injected entries are
        # managed by the dedicated media UI, not the chat-model card list.
        models.select! { |m| Clacky::AgentConfig.chat_model?(@agent_config.models[m[:index]]) }
        # Capabilities follow the model the *session* is actually running on
        # (it may differ from the global default after a per-session switch).
        query   = URI.decode_www_form(req.query_string.to_s).to_h
        cfg     = config_for_session(query["session_id"]) || @agent_config
        json_response(res, 200, {
          models: models,
          current_index: @agent_config.current_model_index,
          current_id: @agent_config.current_model&.dig("id"),
          media_capabilities: media_capabilities_payload(cfg)
        })
      end

      # POST /api/backup/restore — accept a tar.gz upload, swap it in over
      # ~/.clacky, then hot-restart.
      #
      # The archive can be several hundred MB while ~/.clacky can be several
      # GB, so nothing here buffers or copies the whole tree: the upload is
      # streamed to disk, extracted into a sibling staging directory, and
      # swapped in with two renames. A bad archive therefore never leaves
      # ~/.clacky half-overwritten.
      def api_backup_restore(req, res)
        clacky_dir  = File.expand_path("~/.clacky")
        parent      = File.dirname(clacky_dir)
        stamp       = Time.now.strftime("%Y%m%d-%H%M%S")
        tmp_archive = File.join(Dir.tmpdir, "clacky-restore-#{stamp}.tar.gz")
        staging     = File.join(parent, ".clacky-restore-#{stamp}")
        retired     = File.join(parent, ".clacky-pre-restore-#{stamp}")

        received = 0
        File.open(tmp_archive, "wb") do |f|
          req.body do |chunk|
            received += chunk.bytesize
            f.write(chunk)
          end
        end
        return json_response(res, 400, { error: "Empty body" }) if received.zero?
        unless gzip_archive?(tmp_archive)
          return json_response(res, 400, { error: "Not a .tar.gz archive" })
        end

        FileUtils.rm_rf(staging)
        FileUtils.mkdir_p(staging)
        unless system("tar", "-xzf", tmp_archive, "-C", staging)
          FileUtils.rm_rf(staging)
          return json_response(res, 500, { error: "Failed to extract archive" })
        end

        FileUtils.rm_rf(retired)
        File.rename(clacky_dir, retired)
        begin
          File.rename(staging, clacky_dir)
        rescue => e
          File.rename(retired, clacky_dir)
          raise e
        end

        json_response(res, 200, { ok: true })

        Clacky::ThreadRegistry.spawn(name: "exec-restart") do
          sleep 0.5
          if @master_pid
            begin
              Process.kill("USR1", @master_pid)
            rescue Errno::ESRCH
              standalone_exec_restart
            end
          else
            standalone_exec_restart
          end
        end
      rescue => e
        FileUtils.rm_rf(staging) if staging && Dir.exist?(staging)
        json_response(res, 500, { ok: false, error: e.message })
      ensure
        FileUtils.rm_f(tmp_archive) if tmp_archive
      end

      # A restore leaves the previous tree behind as .clacky-pre-restore-*, so
      # the swap stays reversible until the new worker is up. Keeping it any
      # longer just wastes gigabytes.
      private def sweep_pre_restore_dirs
        pattern = File.join(File.dirname(File.expand_path("~/.clacky")), ".clacky-pre-restore-*")
        dirs    = Dir.glob(pattern)
        return if dirs.empty?

        Clacky::ThreadRegistry.spawn(name: "sweep-pre-restore") do
          dirs.each do |dir|
            begin
              FileUtils.rm_rf(dir)
            rescue => e
              Clacky::Logger.warn("[HttpServer] could not remove #{dir}: #{e.class}: #{e.message}")
            end
          end
        end
      end

      private def gzip_archive?(path)
        File.open(path, "rb") { |f| f.read(2) } == "\x1F\x8B".b
      end

      # POST /api/backup/open-folder — open the backup destination in Finder/Explorer
      def api_backup_open_folder(res)
        dest = BackupManager.status["dest_dir"]
        FileUtils.mkdir_p(dest)
        host_os = RbConfig::CONFIG["host_os"]
        if host_os =~ /darwin/
          system("open", dest)
        elsif host_os =~ /linux/
          if File.exist?("/proc/version") && File.read("/proc/version").downcase.include?("microsoft")
            windows_path, = Open3.capture2("wslpath", "-w", dest)
            system("explorer.exe", windows_path.strip) unless windows_path.strip.empty?
          else
            system("xdg-open", dest)
          end
        end
        json_response(res, 200, { ok: true, dest_dir: dest })
      rescue => e
        json_response(res, 500, { ok: false, error: e.message })
      end

      # Resolve the AgentConfig for a given session, falling back to nil when
      # the session isn't live so callers can use the global config instead.
      def config_for_session(session_id)
        return nil if session_id.to_s.strip.empty?
        return nil unless @registry.ensure(session_id)

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        agent&.config
      end

      # Capability summary for the model dropdown's footer.
      #   vision — true when the current default model handles images itself
      #            OR a vision sidecar is configured (ocr_state covers both).
      #   image/video/audio — true only when a dedicated sidecar is configured;
      #            the chat model can never generate these on its own.
      def media_capabilities_payload(cfg = @agent_config)
        ocr = cfg.ocr_state
        out = {
          vision: {
            configured: !!ocr["configured"],
            primary:    !!ocr["primary"],
            model:      ocr["model"]
          }
        }
        Clacky::Providers::MEDIA_KINDS.each do |t|
          state = cfg.media_state(t)
          out[t] = { configured: !!state["configured"], primary: !!state["primary"], model: state["model"] }
        end
        out
      end

      # GET /api/config/settings — return advanced settings
      def api_get_settings(res)
        json_response(res, 200, {
          ok: true,
          enable_compression: @agent_config.enable_compression,
          enable_idle_compression: @agent_config.enable_idle_compression,
          enable_prompt_caching: @agent_config.enable_prompt_caching,
          memory_update_enabled: @agent_config.memory_update_enabled,
          memory_inject_enabled: @agent_config.memory_inject_enabled,
          default_agent: resolved_default_agent,
          default_working_dir: default_working_dir,
          proxy_url: @agent_config.proxy_url.to_s,
          clacky_license_server: effective_clacky_license_server,
          chat_only: @agent_config.chat_only == true
        })
      end

      # PATCH /api/config/settings — update advanced settings
      def api_update_settings(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        source_requested = body.key?("clacky_license_server")
        normalized_source = nil
        if source_requested
          begin
            normalized_source = normalize_http_origin(body["clacky_license_server"])
          rescue ArgumentError => e
            return json_response(res, 422, { ok: false, error: e.message })
          end
        end

        if body.key?("default_agent")
          id = body["default_agent"].to_s.strip
          unless selectable_agent_ids.include?(id)
            return json_response(res, 422, { ok: false, error: "Unknown agent: #{id}" })
          end
        end

        new_default_working_dir = nil
        if body.key?("default_working_dir")
          raw = body["default_working_dir"].to_s.strip
          unless raw.empty?
            expanded = File.expand_path(raw.start_with?("~") ? raw.sub(/\A~/, Dir.home) : raw)
            if File.exist?(expanded) && !File.directory?(expanded)
              return json_response(res, 422, { error: "default_working_dir must be a directory" })
            end
            new_default_working_dir = expanded
          end
        end

        if body.key?("enable_compression")
          @agent_config.enable_compression = !!body["enable_compression"]
        end
        if body.key?("enable_idle_compression")
          @agent_config.enable_idle_compression = !!body["enable_idle_compression"]
        end
        if body.key?("enable_prompt_caching")
          @agent_config.enable_prompt_caching = !!body["enable_prompt_caching"]
        end
        if body.key?("memory_update_enabled")
          @agent_config.memory_update_enabled = !!body["memory_update_enabled"]
        end
        if body.key?("memory_inject_enabled")
          @agent_config.memory_inject_enabled = !!body["memory_inject_enabled"]
        end
        if body.key?("chat_only")
          wants_chat_only = !!body["chat_only"]
          if wants_chat_only && chat_only_key.to_s.empty?
            return json_response(res, 422, {
              ok: false,
              error: "chat_only requires an access key (~/.clacky/access_key)"
            })
          end
          @agent_config.chat_only = wants_chat_only
        end
        @agent_config.default_agent = body["default_agent"] if body.key?("default_agent")
        @agent_config.default_working_dir = new_default_working_dir if body.key?("default_working_dir")
        if body.key?("proxy_url")
          raw = body["proxy_url"].to_s.strip
          if raw.empty?
            @agent_config.proxy_url = nil
          else
            begin
              uri = URI.parse(raw)
              unless uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty?
                return json_response(res, 422, { error: "proxy_url must be a valid http(s) URL" })
              end
            rescue URI::InvalidURIError
              return json_response(res, 422, { error: "proxy_url is not a valid URL" })
            end
            @agent_config.proxy_url = raw
          end
        end

        source_changed = source_requested &&
                         normalized_source != effective_clacky_license_server
        deactivate_brand! if source_changed
        @agent_config.clacky_license_server = normalized_source if source_requested

        @agent_config.save
        payload = { ok: true }
        if source_requested
          payload.merge!(
            clacky_license_server: normalized_source,
            source_changed: source_changed,
            restarting: source_changed
          )
        end
        json_response(res, 200, payload)
        schedule_restart if source_changed
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      private def effective_clacky_license_server
        source = @agent_config.clacky_license_server.to_s.strip
        source = ENV["CLACKY_LICENSE_SERVER"].to_s.strip if source.empty?
        source = Clacky::PlatformHttpClient::PRIMARY_HOST if source.empty?
        normalize_http_origin(source)
      rescue ArgumentError
        source
      end

      private def worker_clacky_license_server
        source = ENV["CLACKY_LICENSE_SERVER"].to_s.strip
        source = Clacky::PlatformHttpClient::PRIMARY_HOST if source.empty?
        normalize_http_origin(source)
      rescue ArgumentError
        source
      end

      private def normalize_http_origin(value)
        raw = value.to_s.strip
        uri = URI.parse(raw)
        scheme = uri.scheme.to_s.downcase
        host = uri.host.to_s.downcase
        path = uri.path.to_s

        valid = uri.is_a?(URI::HTTP) &&
                %w[http https].include?(scheme) &&
                !host.empty? &&
                uri.userinfo.nil? &&
                (path.empty? || path == "/") &&
                uri.query.nil? &&
                uri.fragment.nil?
        unless valid
          raise ArgumentError,
                "clacky_license_server must be an HTTP/HTTPS origin without credentials, path, query, or fragment"
        end

        default_port = scheme == "https" ? 443 : 80
        port_suffix = uri.port == default_port ? "" : ":#{uri.port}"
        "#{scheme}://#{host}#{port_suffix}"
      rescue URI::InvalidURIError
        raise ArgumentError, "clacky_license_server is not a valid URL"
      end

      # DEPRECATED: this endpoint previously accepted the entire models array
      # and replaced @models in place. That design was fragile — any missing
      # or stale field on ANY row could wipe other rows' api_keys. It has
      # been removed in favour of single-item RESTful endpoints below:
      #   POST   /api/config/models              — add one model
      #   PATCH  /api/config/models/:id          — update one model
      #   DELETE /api/config/models/:id          — remove one model
      #   POST   /api/config/models/:id/default  — set one model as default
      #
      # Each handler only touches the single targeted entry, so a bug in any
      # one call can never corrupt unrelated models. Front-end code must
      # never send "the whole list" anymore.

      # Normalize an incoming api_format value into one of the supported
      # explicit formats ("anthropic-messages" / "openai-completions" /
      # "openai-responses"), or nil for auto. Returns :invalid for unsupported
      # values so callers can reject the request outright.
      private def normalize_api_format(value)
        return nil if value.nil? || value.to_s.strip.empty?
        v = value.to_s.strip
        return v if %w[anthropic-messages openai-completions openai-responses].include?(v)
        :invalid
      end

      # Whether a stored row is backed by a subscription login. The endpoint is
      # the durable evidence: rows saved before the flag existed still carry a
      # subscription base_url, while the provider id cannot tell the two modes
      # apart once a provider offers both.
      private def subscription_row?(entry)
        return false unless entry
        return true if entry["oauth"]
        !Clacky::Providers.oauth_config_for_base_url(entry["base_url"]).nil?
      end

      # POST /api/config/models
      # Body: { model, base_url, api_key, anthropic_format, api_format?, type? }
      # Creates a new model entry, returns { ok:true, id, index } so the
      # frontend can record the new id without reloading the whole list.
      def api_add_model(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        api_format = normalize_api_format(body["api_format"])
        return json_response(res, 422, { error: "invalid api_format" }) if api_format == :invalid

        provider_id = body["provider_id"].to_s.strip
        provider_id = nil if provider_id.empty?
        model    = body["model"].to_s.strip
        base_url = body["base_url"].to_s.strip
        api_key  = body["api_key"].to_s
        # When duplicating, the frontend sends source_id so we can inherit the
        # real key without ever transmitting it back to the client.
        if api_key.empty? || api_key.include?("****")
          source_id = body["source_id"].to_s
          unless source_id.empty?
            source  = @agent_config.models.find { |m| m["id"] == source_id }
            api_key = source["api_key"].to_s if source
          end
        end
        # A subscription login authenticates with an OAuth token stored outside
        # config.yml, so an empty key is valid once the account is linked. The
        # request says which mode it is: a provider can offer both a key
        # endpoint and a subscription endpoint, and only the modal knows which
        # tab the user is on.
        subscription = body["oauth"] == true ||
                       !Clacky::Providers.oauth_config_for_base_url(base_url).nil?
        oauth_login = subscription && !provider_id.nil? &&
                      Clacky::OAuth::Registry.token_manager(provider_id).present?
        if (api_key.empty? || api_key.include?("****")) && !oauth_login
          return json_response(res, 422, { error: "api_key is required" })
        end

        entry = {
          "id"               => SecureRandom.uuid,
          "model"            => model,
          "base_url"         => base_url,
          "api_key"          => api_key,
          "anthropic_format" => body["anthropic_format"] || false,
          "provider_id"      => provider_id
        }
        entry["oauth"] = true if subscription
        caps = body["capabilities"]
        if caps.is_a?(Hash) && !caps.empty?
          entry["capabilities"] = caps.each_with_object({}) { |(k, v), h| h[k.to_s] = v == true }
        end
        remark = body["remark"].to_s.strip
        entry["remark"] = remark unless remark.empty?
        entry["api_format"] = api_format if api_format
        type = body["type"].to_s
        unless type.empty?
          # Preserve the single-slot "default" invariant.
          if type == "default"
            @agent_config.models.each { |m| m.delete("type") if m["type"] == "default" }
          end
          entry["type"] = type
        end

        @agent_config.models << entry
        # If this is the only model and no default marker exists yet,
        # adopt it as the default so downstream lookups resolve cleanly.
        if @agent_config.models.none? { |m| m["type"] == "default" }
          entry["type"] = "default"
          @agent_config.current_model_id    = entry["id"]
          @agent_config.current_model_index = @agent_config.models.length - 1
        elsif type == "default"
          # Re-anchor current_* to the newly-defaulted entry.
          @agent_config.current_model_id    = entry["id"]
          @agent_config.current_model_index = @agent_config.models.length - 1
        end

        @agent_config.save
        json_response(res, 200, {
          ok:    true,
          id:    entry["id"],
          index: @agent_config.models.length - 1
        })
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      # PATCH /api/config/models/:id
      # Body: any subset of { model, base_url, api_key, anthropic_format, type }
      #                       provider_id, capabilities, remark }
      # Rules (the whole reason we moved off bulk save):
      #   - Missing key  → field untouched
      #   - api_key with "****" (masked display value) → IGNORED (never overwrites)
      #   - api_key empty string → IGNORED (defensive; treat as "not changed")
      #   - api_key real non-masked value → stored
      #   - api_format null/empty → cleared (back to auto)
      #   - api_format unsupported value → 422
      #   - type="default" transparently clears the marker on other models
      #   - capabilities is a hash like { vision: false }; empty hash clears it
      #   - Unknown id → 404
      def api_update_model(id, req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        target = @agent_config.models.find { |m| m["id"] == id }
        return json_response(res, 404, { error: "model not found" }) unless target

        # Validate before any mutation: target is a live reference inside
        # @agent_config.models, so an early 422 return after partial writes
        # would leave the in-memory config poisoned until the next save.
        api_format = nil
        if body.key?("api_format")
          api_format = normalize_api_format(body["api_format"])
          return json_response(res, 422, { error: "invalid api_format" }) if api_format == :invalid
        end

        if body.key?("model")
          v = body["model"].to_s.strip
          target["model"] = v unless v.empty?
        end
        if body.key?("base_url")
          v = body["base_url"].to_s.strip
          target["base_url"] = v unless v.empty?
        end
        if body.key?("anthropic_format")
          target["anthropic_format"] = !!body["anthropic_format"]
        end
        if body.key?("api_format")
          if api_format.nil?
            target.delete("api_format")
          else
            target["api_format"] = api_format
          end
        end
        if body.key?("provider_id")
          v = body["provider_id"].to_s.strip
          if v.empty?
            target.delete("provider_id")
          else
            target["provider_id"] = v
          end
        end
        # The modal reports which auth tab the row was saved from; a row that
        # moved off the subscription endpoint must drop the flag, otherwise the
        # card would keep claiming an account login it no longer uses.
        if body.key?("oauth")
          if body["oauth"]
            target["oauth"] = true
          else
            target.delete("oauth")
          end
        end
        if body.key?("capabilities")
          caps = body["capabilities"]
          if caps.is_a?(Hash) && !caps.empty?
            target["capabilities"] = caps.each_with_object({}) { |(k, v), h| h[k.to_s] = v == true }
          else
            target.delete("capabilities")
          end
        end
        if body.key?("remark")
          v = body["remark"].to_s.strip
          if v.empty?
            target.delete("remark")
          else
            target["remark"] = v
          end
        end
        if body.key?("api_key")
          new_key = body["api_key"].to_s
          # Only store a real, unmasked, non-empty value. This is the
          # single place the "api_key disappeared" bug can no longer
          # happen — there is no path that writes "" into api_key.
          if !new_key.empty? && !new_key.include?("****")
            target["api_key"] = new_key
          end
        end
        if body.key?("type")
          new_type = body["type"]
          new_type = nil if new_type.is_a?(String) && new_type.strip.empty?
          if new_type == "default"
            @agent_config.models.each do |m|
              next if m["id"] == id
              m.delete("type") if m["type"] == "default"
            end
            target["type"] = "default"
            @agent_config.current_model_id    = target["id"]
            @agent_config.current_model_index = @agent_config.models.find_index { |m| m["id"] == id } || 0
          elsif new_type.nil?
            target.delete("type")
          else
            target["type"] = new_type
          end
        end

        @agent_config.save
        json_response(res, 200, { ok: true })
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      # DELETE /api/config/models/:id
      def api_delete_model(id, res)
        models = @agent_config.models
        return json_response(res, 404, { error: "model not found" }) unless models.any? { |m| m["id"] == id }
        return json_response(res, 422, { error: "cannot delete the last model" }) if models.length <= 1

        index = models.find_index { |m| m["id"] == id }
        removed = models.delete_at(index)

        # Re-anchor current_* if we just deleted the active model.
        if @agent_config.current_model_id == removed["id"]
          new_default = models.find { |m| m["type"] == "default" } || models.first
          # If the removed model was the default, promote the new current
          # model so the config always has exactly one default entry.
          if removed["type"] == "default" && new_default && new_default["type"] != "default"
            new_default["type"] = "default"
          end
          @agent_config.current_model_id    = new_default["id"]
          @agent_config.current_model_index = models.find_index { |m| m["id"] == new_default["id"] } || 0
        elsif @agent_config.current_model_index >= models.length
          @agent_config.current_model_index = models.length - 1
        end

        @agent_config.save
        # A subscription login has no api_key to forget, so the credential file
        # would outlive the row that references it. Treat removing the last row
        # of a provider as logging out.
        purge_orphan_oauth_credentials(removed)
        json_response(res, 200, { ok: true })
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      # POST /api/config/models/:id/default
      # Makes the identified model the new "default" (global initial model
      # for new sessions AND current model for this server instance).
      def api_set_default_model(id, res)
        ok = @agent_config.set_default_model_by_id(id)
        return json_response(res, 404, { error: "model not found" }) unless ok

        @agent_config.current_model_id    = id
        @agent_config.current_model_index = @agent_config.models.find_index { |m| m["id"] == id } || 0
        @agent_config.save
        json_response(res, 200, { ok: true })
      rescue => e
        json_response(res, 422, { error: e.message })
      end

      # The UI never sends a stored key back in cleartext: editing an existing
      # model sends the masked placeholder. Resolve the real key by model id,
      # then by index, then fall back to the current default entry.
      private def resolve_masked_api_key(body)
        api_key = body["api_key"].to_s
        return api_key unless api_key.include?("****")

        model_id = body["id"].to_s
        entry = nil
        entry = @agent_config.models.find { |m| m["id"] == model_id } unless model_id.empty?
        entry = @agent_config.models[body["index"].to_i] if entry.nil? && body.key?("index")
        entry ||= @agent_config.models[@agent_config.current_model_index]
        entry ? entry["api_key"].to_s : ""
      end

      # POST /api/config/test — test connection for a single model config
      # Body: { model, base_url, api_key, anthropic_format }
      def api_test_config(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        api_key = resolve_masked_api_key(body)

        model            = body["model"].to_s
        base_url         = body["base_url"].to_s
        anthropic_format = body["anthropic_format"] || false
        api_format       = normalize_api_format(body["api_format"])
        return json_response(res, 422, { error: "invalid api_format" }) if api_format == :invalid

        result, used_base_url = try_test_with_base_url(api_key, base_url, model, anthropic_format, api_format)

        if result[:success] && used_base_url != base_url
          json_response(res, 200, {
            ok:                  true,
            message:             "Connected (auto-corrected base_url to add /v1)",
            effective_base_url:  used_base_url
          })
        elsif result[:success]
          json_response(res, 200, { ok: true, message: "Connected successfully" })
        else
          json_response(res, 200, { ok: false, message: result[:error].to_s, error_code: result[:error_code] })
        end
      rescue => e
        json_response(res, 200, { ok: false, message: e.message })
      end

      # POST /api/config/models/list — discover the model ids a custom
      # endpoint serves. Body: { base_url, api_key, api_format }
      #
      # The Model field of the "Add Model" modal can't fall back to a preset
      # list for custom providers, so the frontend calls this to offer the ids
      # the endpoint actually exposes (issue #559). api_format is accepted for
      # parity with POST /api/config/test; the fetch itself is the OpenAI-style
      # Bearer GET /models shared with the media preflight.
      def api_list_models(req, res)
        body = parse_json_body(req)
        return json_response(res, 400, { error: "Invalid JSON" }) unless body

        base_url = body["base_url"].to_s.strip
        return json_response(res, 422, { error: "base_url is required" }) if base_url.empty?

        api_key = resolve_masked_api_key(body)
        return json_response(res, 422, { error: "api_key is required" }) if api_key.empty?

        api_format = normalize_api_format(body["api_format"])
        return json_response(res, 422, { error: "invalid api_format" }) if api_format == :invalid

        result = Clacky::Server::ModelsClient.model_ids(base_url: base_url, api_key: api_key)
        return json_response(res, 200, { ok: false, message: result[:message] }) unless result[:ok]

        models  = result[:ids]
        message = models.empty? ? "Endpoint returned no models" : "Found #{models.length} models"
        json_response(res, 200, { ok: true, models: models, message: message })
      rescue StandardError => e
        json_response(res, 200, { ok: false, message: e.message })
      end

      # ── Provider OAuth (subscription login) ─────────────────────────────────
      #
      # The device grant is driven in two steps so a browser round trip never
      # blocks a server thread: `start` opens a flow, the frontend polls `poll`
      # at the server-advertised interval. Tokens land in the credential store,
      # never in config.yml.

      # GET /api/config/oauth?provider_id=kimi
      # Local state only — no network call, so the settings modal can render
      # instantly. Subscription validity is a separate `probe`.
      def api_oauth_status(req, res)
        provider_id = req.query["provider_id"].to_s
        return json_response(res, 422, { ok: false, error: "provider_id is required" }) if provider_id.empty?
        return json_response(res, 422, { ok: false, error: "provider does not support OAuth login" }) unless Clacky::Providers.oauth?(provider_id)

        state = Clacky::OAuth::Registry.token_manager(provider_id).status
        json_response(res, 200, { ok: true, provider_id: provider_id, connected: state[:connected], expires_at: state[:expires_at] })
      end

      # POST /api/config/oauth/start  { provider_id }
      def api_oauth_start(req, res)
        body = parse_json_body(req) || {}
        provider_id = body["provider_id"].to_s
        return json_response(res, 422, { ok: false, error: "provider_id is required" }) if provider_id.empty?
        return json_response(res, 422, { ok: false, error: "provider does not support OAuth login" }) unless Clacky::Providers.oauth?(provider_id)

        begin
          start = Clacky::OAuth::Registry.device_flow(provider_id).start
        rescue Clacky::OAuth::DeviceFlow::Error, Clacky::OAuth::Http::Error => e
          return json_response(res, 502, { ok: false, error: e.message })
        end

        flow_id  = SecureRandom.hex(8)
        lifetime = start.expires_in.positive? ? start.expires_in : 600
        @oauth_mutex.synchronize do
          @oauth_flows[flow_id] = {
            provider_id:   provider_id,
            device_code:   start.device_code,
            code_verifier: start.code_verifier,
            interval:      start.interval,
            deadline:      Time.now.to_i + lifetime
          }
        end

        json_response(res, 200, {
          ok:                        true,
          flow_id:                   flow_id,
          provider_id:               provider_id,
          user_code:                 start.user_code,
          verification_uri:          start.verification_uri,
          verification_uri_complete: start.verification_uri_complete,
          interval:                  start.interval,
          expires_in:                lifetime
        })
      end

      # POST /api/config/oauth/poll  { flow_id }
      def api_oauth_poll(req, res)
        body    = parse_json_body(req) || {}
        flow_id = body["flow_id"].to_s
        flow    = @oauth_mutex.synchronize { @oauth_flows[flow_id] }
        return json_response(res, 200, { ok: false, status: "expired" }) if flow.nil?

        if Time.now.to_i > flow[:deadline]
          @oauth_mutex.synchronize { @oauth_flows.delete(flow_id) }
          return json_response(res, 200, { ok: false, status: "expired" })
        end

        begin
          result = Clacky::OAuth::Registry.device_flow(flow[:provider_id]).poll(
            flow[:device_code],
            code_verifier: flow[:code_verifier]
          )
        rescue Clacky::OAuth::DeviceFlow::Error, Clacky::OAuth::Http::Error => e
          return json_response(res, 502, { ok: false, status: "error", error: e.message })
        end

        case result.status
        when :success
          @oauth_mutex.synchronize { @oauth_flows.delete(flow_id) }
          Clacky::OAuth::Registry.token_manager(flow[:provider_id]).save(result.token)
          json_response(res, 200, { ok: true, status: "success", provider_id: flow[:provider_id] })
        when :expired
          @oauth_mutex.synchronize { @oauth_flows.delete(flow_id) }
          json_response(res, 200, { ok: false, status: "expired" })
        when :error
          @oauth_mutex.synchronize { @oauth_flows.delete(flow_id) }
          message = result.error_description.to_s
          message = result.error.to_s if message.empty?
          json_response(res, 200, { ok: false, status: "error", error: message })
        else
          json_response(res, 200, { ok: true, status: "pending", interval: flow[:interval] })
        end
      end

      # POST /api/config/oauth/probe  { provider_id }
      # Whether the logged-in account actually holds a subscription: the coding
      # endpoint answers /models only for entitled accounts.
      def api_oauth_probe(req, res)
        body = parse_json_body(req) || {}
        provider_id = body["provider_id"].to_s
        return json_response(res, 422, { ok: false, error: "provider_id is required" }) if provider_id.empty?

        config = Clacky::Providers.oauth_config(provider_id)
        url    = config && config["subscription_probe"]
        return json_response(res, 200, { ok: true, subscription: "unknown" }) if url.to_s.empty?

        token = Clacky::OAuth::Registry.token_manager(provider_id).access_token
        return json_response(res, 200, { ok: true, subscription: "none" }) if token.to_s.empty?

        begin
          response = Clacky::OAuth::Http.request(
            "GET", url,
            "Authorization" => "Bearer #{token}",
            "Accept"        => "application/json"
          )
        rescue Clacky::OAuth::Http::Error => e
          return json_response(res, 200, { ok: false, subscription: "unknown", error: e.message })
        end

        json_response(res, 200, { ok: true, subscription: subscription_state(response, config) })
      end

      # DELETE /api/config/oauth  { provider_id }
      def api_oauth_logout(req, res)
        body = parse_json_body(req) || {}
        provider_id = body["provider_id"].to_s
        return json_response(res, 422, { ok: false, error: "provider_id is required" }) if provider_id.empty?

        Clacky::OAuth::Registry.token_manager(provider_id).delete
        Clacky::OAuth::Registry.forget(provider_id)
        json_response(res, 200, { ok: true })
      end

      private def purge_orphan_oauth_credentials(removed)
        provider_id = @agent_config.provider_id_for(removed)
        return unless provider_id && Clacky::Providers.oauth?(provider_id)
        return if @agent_config.models.any? { |m| @agent_config.provider_id_for(m) == provider_id }

        Clacky::OAuth::Registry.token_manager(provider_id).delete
        Clacky::OAuth::Registry.forget(provider_id)
      end

      # Probe endpoints report either "this endpoint is reachable" or an
      # account field, depending on the provider. A provider that declares
      # `subscription_inactive` (field path -> values that mean "not
      # subscribed") is judged on that field, because reachability alone
      # says nothing: Kimi's /models answers 200 for free accounts.
      private def subscription_state(response, config)
        inactive = config.is_a?(Hash) ? config["subscription_inactive"] : nil
        return subscription_state_by_status(response) unless inactive.is_a?(Hash) && !inactive.empty?
        return "none" if [401, 403, 404].include?(response.status)
        return "unknown" unless response.status == 200

        body = begin
          JSON.parse(response.body.to_s)
        rescue JSON::ParserError
          nil
        end
        return "active" unless body.is_a?(Hash)

        inactive.each do |path, values|
          value = path.to_s.split(".").reduce(body) do |node, key|
            node.is_a?(Hash) ? node[key] : nil
          end
          next if value.nil?
          return "none" if Array(values).any? { |v| v.to_s.casecmp(value.to_s).zero? }
        end

        "active"
      end

      private def subscription_state_by_status(response)
        return "active" if response.status == 200 && !response.body.to_s.strip.empty?
        return "none" if [401, 403, 404].include?(response.status)

        "unknown"
      end

      private def try_test_with_base_url(api_key, base_url, model, anthropic_format, api_format)
        result = run_test_connection(api_key, base_url, model, anthropic_format, api_format)
        return [result, base_url] if result[:success]
        return [result, base_url] unless result[:status] == 404
        return [result, base_url] if base_url.match?(%r{/v\d+/?\z})

        candidate = "#{base_url.chomp("/")}/v1"
        retried   = run_test_connection(api_key, candidate, model, anthropic_format, api_format)
        retried[:success] ? [retried, candidate] : [result, base_url]
      end

      private def run_test_connection(api_key, base_url, model, anthropic_format, api_format)
        client = Clacky::Client.new(
          api_key,
          base_url:         base_url,
          model:            model,
          anthropic_format: anthropic_format,
          api_format:       api_format
        )
        client.test_connection(model: model)
      end

      private def preset_model_capabilities(id, preset)
        names = (preset["models"] || []) | (preset["model_capabilities"] || {}).keys
        names.each_with_object({}) do |name, out|
          caps = Clacky::Providers.capabilities(id, model_name: name)
          out[name] = caps unless caps.empty?
        end
      end

      # GET /api/providers — return built-in provider presets for quick setup
      # Connection parameters of a provider's subscription mode. Only the
      # fields the modal needs to build a row — the OAuth client id, auth host
      # and device headers stay server-side.
      private def oauth_connection_for(preset)
        oauth = preset["oauth"]
        return nil unless oauth.is_a?(Hash)
        {
          base_url:      oauth["base_url"],
          api:           oauth["api"],
          default_model: oauth["default_model"],
          models:        oauth["models"] || [],
          plan_url:      oauth["plan_url"]
        }
      end

      def api_list_providers(res)
        providers = Clacky::Providers::PRESETS.map do |id, preset|
          {
            id:                id,
            name:              preset["name"],
            # Optional i18n key for the display name (localised per UI language);
            # frontend falls back to `name` when absent or untranslated.
            name_key:          preset["name_key"],
            base_url:          preset["base_url"],
            default_model:     preset["default_model"],
            # Preset transport protocol; the frontend shows this as the
            # "auto" resolution target in the API format dropdown (issue #466).
            api:               preset["api"],
            models:            preset["models"] || [],
            # Frontend uses this to render a Base URL dropdown (regional /
            # billing-plan variants) when present. Absent for single-endpoint
            # providers — UI renders a plain text input in that case.
            endpoint_variants: preset["endpoint_variants"],
            website_url:       preset["website_url"],
            # Providers with an OAuth block can be linked by subscription login
            # instead of pasting an API key.
            oauth:             preset.key?("oauth"),
            # Subscription mode talks to its own endpoint, protocol and model
            # alias — the modal swaps the whole connection triple when the user
            # flips to that tab, so it needs the values up front.
            oauth_connection:  oauth_connection_for(preset),
            # Lets the custom-provider form infer capabilities from a typed model name.
            model_capabilities: preset_model_capabilities(id, preset)
          }
        end
        json_response(res, 200, { providers: providers })
      end

      # GET /api/sessions/:id/messages?limit=20&before=1709123456.789
      # Replays conversation history for a session via the agent's replay_history method.
      # Returns a list of UI events (same format as WS events) for the frontend to render.
      def api_session_messages(session_id, req, res)
        unless @registry.ensure(session_id)
          Clacky::Logger.warn("[messages] registry.ensure failed", session_id: session_id)
          return json_response(res, 404, { error: "Session not found" })
        end

        # Parse query params
        query   = URI.decode_www_form(req.query_string.to_s).to_h
        limit   = [query["limit"].to_i.then { |n| n > 0 ? n : 20 }, 100].min
        before  = query["before"]&.to_f

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }

        unless agent
          Clacky::Logger.warn("[messages] agent is nil", session_id: session_id)
          if query["navigation"] == "1"
            return json_response(res, 200, { sources: [], total: 0 })
          end
          if query["previews"]
            return json_response(res, 200, { previews: [] })
          end
          if query["preview"]
            return json_response(res, 409, { error: "History location is no longer available" })
          end
          return json_response(res, 200, { events: [], has_more: false })
        end

        # Collect events emitted by replay_history via a lightweight collector UI
        if query["navigation"] == "1"
          return json_response(res, 200, agent.history_navigation)
        end
        if query["previews"]
          ids = JSON.parse(query["previews"])
          raise ArgumentError, "History locations must be an array" unless ids.is_a?(Array)

          return json_response(res, 200, { previews: agent.history_navigation_previews(ids: ids) })
        end
        if query["preview"]
          return json_response(res, 200, agent.history_navigation_preview(id: query["preview"]))
        end
        collected = []
        collector = HistoryCollector.new(session_id, collected)
        if query["window"] == "1"
          result = agent.replay_history_window(collector, limit: limit, around: query["around"],
            before_id: query["before_id"], after_id: query["after_id"])
          ids = result.delete(:round_ids)
          collected.select { |event| event[:type] == "history_user_message" }.each_with_index do |event, index|
            event[:round_id] = ids[index]
          end
        else
          result = agent.replay_history(collector, limit: limit, before: before)
        end

        json_response(res, 200, { events: collected }.merge(result))
      rescue ArgumentError, JSON::ParserError => e
        json_response(res, 409, { error: e.message })
      end

      # ── Project API ───────────────────────────────────────────────────────────

      # GET /api/projects — list all projects
      def api_list_projects(res)
        projects = @project_manager.all
        json_response(res, 200, { projects: projects })
      end

      # POST /api/projects — create a new project
      # Body: { name:, description:?, color:?, icon:?, working_dir:? }
      def api_create_project(req, res)
        body        = parse_json_body(req)
        name        = body["name"].to_s.strip
        return json_response(res, 400, { error: "name is required" }) if name.empty?

        description = body["description"]
        color       = body["color"]
        icon        = body["icon"]
        working_dir = body["working_dir"].to_s.strip
        working_dir = working_dir.empty? ? nil : File.expand_path(working_dir)

        project = @project_manager.create(name: name, description: description, color: color, icon: icon, working_dir: working_dir)
        json_response(res, 201, { project: project })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # GET /api/projects/:id/git?dir= — branch state of a work tree, used by
      # the new-session branch picker. `dir` overrides the project's own
      # working dir, since a session may run in a different repo. `repo: false`
      # covers a missing working dir, a missing directory, and plain non-git
      # folders, so the picker can simply hide itself.
      def api_project_git(project_id, req, res)
        project = @project_manager.find(project_id)
        return json_response(res, 404, { error: "Project not found" }) unless project

        dir = git_work_tree(project, git_dir_param(req))
        return json_response(res, 200, { repo: false }) unless dir

        json_response(res, 200, {
          repo:     true,
          branch:   Clacky::Server::GitPanel.branch_name(dir),
          branches: Clacky::Server::GitPanel.branches(dir),
        })
      end

      # POST /api/projects/:id/git/checkout — body: { branch:, create:?, from:?, dir:? }
      # Switches a work tree. `create: true` branches off `from`, which may be
      # a remote ref (origin/feature) to get a tracking branch.
      def api_project_git_checkout(project_id, req, res)
        project = @project_manager.find(project_id)
        return json_response(res, 404, { error: "Project not found" }) unless project

        body = parse_json_body(req)
        dir  = git_work_tree(project, body["dir"])
        return json_response(res, 400, { error: "Not a git repository" }) unless dir

        result = Clacky::Server::GitPanel.checkout(
          dir,
          branch: body["branch"],
          create: body["create"] == true,
          from:   body["from"]
        )

        unless result[:ok]
          return json_response(res, 422, { error: result[:error] })
        end

        json_response(res, 200, {
          ok:       true,
          branch:   Clacky::Server::GitPanel.branch_name(dir),
          branches: Clacky::Server::GitPanel.branches(dir),
        })
      end

      def git_dir_param(req)
        URI.decode_www_form(req.query_string.to_s).to_h["dir"]
      rescue ArgumentError
        nil
      end

      # Resolves the work tree a git request targets: the explicit `dir` when
      # given, otherwise the project's own working dir. Nil when the path is
      # not an existing git repository.
      def git_work_tree(project, dir_param)
        raw = dir_param.to_s.strip
        dir = raw.empty? ? project[:working_dir].to_s : File.expand_path(raw)
        return nil if dir.empty? || !Dir.exist?(dir)
        return nil unless Clacky::Server::GitPanel.repo?(dir)
        dir
      end

      # PATCH /api/projects/:id - update a project
      # Body: { name:?, description:?, color:?, working_dir:?, pinned:? } - only provided fields are changed
      def api_update_project(project_id, req, res)
        body = parse_json_body(req)
        return json_response(res, 404, { error: "Project not found" }) if @project_manager.find(project_id).nil?

        kwargs = {}
        kwargs[:name]        = body["name"]        if body.key?("name")
        kwargs[:description] = body["description"] if body.key?("description")
        kwargs[:color]       = body["color"]        if body.key?("color")
        kwargs[:icon]        = body["icon"]         if body.key?("icon")
        if body.key?("pinned")
          return json_response(res, 400, { error: "pinned must be true or false" }) unless body["pinned"] == true || body["pinned"] == false
          kwargs[:pinned] = body["pinned"]
        end
        if body.key?("working_dir")
          raw_wd = body["working_dir"].to_s.strip
          kwargs[:working_dir] = raw_wd.empty? ? nil : File.expand_path(raw_wd)
        end

        project = @project_manager.update(project_id, **kwargs)
        return json_response(res, 404, { error: "Project not found" }) unless project

        json_response(res, 200, { project: project })
      rescue ArgumentError => e
        json_response(res, 400, { error: e.message })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # DELETE /api/projects/:id — delete a project and all its sessions (soft-delete to trash)
      def api_delete_project(project_id, res)
        return json_response(res, 404, { error: "Project not found" }) unless @project_manager.find(project_id)

        @project_manager.delete(project_id)
        _delete_project_sessions(project_id)

        json_response(res, 200, { ok: true })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # DELETE /api/projects/:id/sessions - delete all sessions in a project but keep the project
      def api_delete_project_sessions(project_id, res)
        return json_response(res, 404, { error: "Project not found" }) unless @project_manager.find(project_id)

        deleted = _delete_project_sessions(project_id)
        json_response(res, 200, { ok: true, deleted: deleted })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # POST /api/projects/:id/sessions/archive - archive every live session in a project
      def api_archive_project_sessions(project_id, res)
        return json_response(res, 404, { error: "Project not found" }) unless @project_manager.find(project_id)

        archived = _archive_project_sessions(project_id)
        json_response(res, 200, { ok: true, archived: archived })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # Sessions already in the archive keep their original archived_at, so the
      # archive page stays ordered by when the user actually put them away.
      private def _archive_project_sessions(project_id)
        archived = 0
        now      = Time.now.iso8601

        @session_manager.all_sessions.each do |session_data|
          next unless session_data[:project_id].to_s == project_id
          next if session_data[:archived_at]

          sid  = session_data[:session_id]
          live = nil
          @registry.with_session(sid) { |s| live = s[:agent] }

          if live
            live.archived_at = now
            @session_manager.save(live.to_session_data(updated_at: Time.now))
          else
            # Untouched on disk: patch the loaded row rather than restoring an
            # agent for every session in the project just to stamp one field.
            @session_manager.save(session_data.merge(archived_at: now, updated_at: now))
          end

          broadcast(sid, { type: "session_updated", session_id: sid, archived_at: now })
          archived += 1
        end
        archived
      end

      private def _delete_project_sessions(project_id)
        deleted = 0
        @session_manager.all_sessions.each do |session_data|
          next unless session_data[:project_id].to_s == project_id

          sid = session_data[:session_id]
          in_registry = @registry.exist?(sid)
          on_disk     = !@session_manager.load(sid).nil?

          @registry.delete(sid) if in_registry
          @session_manager.soft_delete(sid) if on_disk

          broadcast(sid, { type: "session_deleted", session_id: sid })
          unsubscribe_all(sid)
          deleted += 1
        end
        deleted
      end

      # PATCH /api/sessions/:id/project — move a session into or out of a project
      # Body: { project_id: "<id>" } to assign, { project_id: null } to remove
      def api_update_session_project(session_id, req, res)
        body       = parse_json_body(req)
        new_pid    = body.key?("project_id") ? body["project_id"] : :__unset

        return json_response(res, 400, { error: "project_id key is required" }) if new_pid == :__unset

        # Validate the target project exists (skip when clearing)
        if new_pid && @project_manager.find(new_pid.to_s).nil?
          return json_response(res, 400, { error: "Project not found" })
        end

        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        return json_response(res, 404, { error: "Session not found" }) unless agent

        agent.project_id = new_pid ? new_pid.to_s : nil
        @session_manager.save(agent.to_session_data(updated_at: Time.now))
        broadcast_session_update(session_id)

        json_response(res, 200, { ok: true, project_id: agent.project_id })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      def api_rename_session(session_id, req, res)
        body = parse_json_body(req)
        new_name = body["name"]&.to_s&.strip
        pinned = body["pinned"]
        archived = body["archived"]

        if !archived.nil? && archived != true && archived != false
          return json_response(res, 400, { error: "archived must be true or false" })
        end

        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        
        # Update name if provided
        if new_name && !new_name.empty?
          agent.rename(new_name)
        end
        
        # Update pinned status if provided
        if !pinned.nil?
          agent.pinned = pinned
        end

        # Update archived status if provided
        if !archived.nil?
          agent.archived_at = archived ? Time.now.iso8601 : nil
        end
        
        # Save session data
        @session_manager.save(agent.to_session_data(updated_at: Time.now))
        
        # Broadcast update event
        update_data = { type: "session_updated", session_id: session_id }
        update_data[:name] = new_name if new_name && !new_name.empty?
        update_data[:pinned] = pinned unless pinned.nil?
        update_data[:archived_at] = agent.archived_at unless archived.nil?
        broadcast(session_id, update_data)
        
        response_data = { ok: true }
        response_data[:name] = new_name if new_name && !new_name.empty?
        response_data[:pinned] = pinned unless pinned.nil?
        response_data[:archived_at] = agent.archived_at unless archived.nil?
        json_response(res, 200, response_data)
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # PATCH /api/sessions/:id/permission_mode — session-only, never global.
      def api_switch_session_permission_mode(session_id, req, res)
        mode = parse_json_body(req)["permission_mode"].to_s
        unless %w[confirm_all auto_approve].include?(mode)
          return json_response(res, 400, { error: "Invalid permission mode" })
        end
        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        @registry.with_session(session_id) do |session|
          agent = session[:agent]
          return json_response(res, 404, { error: "Session not found" }) unless agent
          agent.permission_mode = mode
          @session_manager.save(agent.to_session_data(updated_at: Time.now))
        end
        broadcast_session_update(session_id)
        json_response(res, 200, { ok: true, permission_mode: mode })
      end

      def api_switch_session_model(session_id, req, res)
        body = parse_json_body(req)
        model_id = body["model_id"].to_s.strip

        return json_response(res, 400, { error: "model_id is required" }) if model_id.empty?
        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        agent = nil
        target_model = nil
        @registry.with_session(session_id) do |session|
          # Share task startup's lock; also reject workers still exiting after
          # an interrupt, even if the status has already changed.
          if session[:status] == :running || session[:thread]&.alive?
            return json_response(res, 409, { error: "Cannot switch models while the session is running" })
          end
          agent = session[:agent]
          return json_response(res, 404, { error: "Session not found" }) unless agent
          target_model = @agent_config.models.find { |m| m["id"] == model_id }
          unless target_model
            return json_response(res, 400, { error: "Model not found in configuration" })
          end
          unless agent.switch_model_by_id(model_id)
            return json_response(res, 500, { error: "Failed to switch model" })
          end
          # Coarser models collapse several stops onto one value, so carry the
          # session's intent across to a stop the new model can actually reach.
          carried = Clacky::ReasoningLevels.clamp(target_model["model"], agent.reasoning_effort)
          agent.reasoning_effort = carried if carried
        end
        return json_response(res, 404, { error: "Session not found" }) unless agent

        # Persist the change (saves to session file, NOT global config.yml)
        @session_manager.save(agent.to_session_data(updated_at: Time.now))

        # Broadcast update to all clients
        broadcast_session_update(session_id)

        json_response(res, 200, { ok: true, model_id: model_id, model: target_model["model"] })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # PATCH /api/sessions/:id/reasoning_effort
      # Body: { "reasoning_effort": "off" | "low" | "medium" | "high" | "xhigh" | "max" }
      def api_switch_session_reasoning_effort(session_id, req, res)
        body = parse_json_body(req)
        raw = body["reasoning_effort"]
        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        return json_response(res, 404, { error: "Session not found" }) unless agent

        agent.reasoning_effort = raw
        # A stop the current model cannot express would silently send the same
        # request as its neighbour, so store the reachable stop instead.
        carried = Clacky::ReasoningLevels.clamp(agent.current_model_info&.dig(:model), agent.reasoning_effort)
        agent.reasoning_effort = carried if carried
        @session_manager.save(agent.to_session_data(updated_at: Time.now))
        broadcast_session_update(session_id)

        json_response(res, 200, { ok: true, reasoning_effort: agent.reasoning_effort })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # PATCH /api/sessions/:id/submodel
      # Body: { "model_name": "dsk-deepseek-v4-pro" | null }
      #
      # Pin this session to a sub-model under its current card without
      # touching credentials or the global @models. Pass null/empty to clear
      # and fall back to the card default. The name must appear in the
      # provider preset's "models" list — anything else is rejected.
      def api_switch_session_submodel(session_id, req, res)
        body = parse_json_body(req)
        raw = body["model_name"]
        model_name = raw.is_a?(String) ? raw.strip : nil

        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        agent = nil
        @registry.with_session(session_id) do |session|
          if session[:status] == :running || session[:thread]&.alive?
            return json_response(res, 409, { error: "Cannot switch models while the session is running" })
          end
          agent = session[:agent]
          return json_response(res, 404, { error: "Session not found" }) unless agent

          if model_name && !model_name.empty?
            info = agent.current_model_info
            # Prefer explicitly saved provider_id, fall back to base_url lookup
            provider_id = info&.dig(:provider_id).to_s.strip.then { |v| v.empty? ? nil : v }
            provider_id ||= (info && Clacky::Providers.find_by_base_url(info[:base_url]))
            allowed = provider_id ? Clacky::Providers.models(provider_id) : []
            if allowed.empty?
              return json_response(res, 400, { error: "Current model has no provider preset; sub-model switching unavailable" })
            end
            unless allowed.include?(model_name)
              return json_response(res, 400, { error: "Sub-model '#{model_name}' not listed under provider '#{provider_id}'" })
            end
          else
            model_name = nil
          end

          agent.set_session_sub_model(model_name)
          carried = Clacky::ReasoningLevels.clamp(agent.current_model_info&.dig(:model), agent.reasoning_effort)
          agent.reasoning_effort = carried if carried
        end
        return json_response(res, 404, { error: "Session not found" }) unless agent
        @session_manager.save(agent.to_session_data(updated_at: Time.now))
        broadcast_session_update(session_id)

        json_response(res, 200, { ok: true, sub_model: agent.current_model_info[:sub_model] })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      # POST /api/sessions/:id/benchmark
      #
      # Speed-test every configured model in one shot so the user can pick the
      # fastest available model for this session. We send a minimal one-token
      # request to each model *in parallel* (one thread per model) and measure
      # total HTTP duration — for non-streaming calls this equals the user's
      # perceived time-to-first-token, so the field is named `ttft_ms` for
      # forward-compatibility with a future streaming implementation.
      #
      # Cost note: each request is `max_tokens: 1` + a 2-byte prompt, so the
      # total cost across a dozen models is well under one cent.
      #
      # Response shape:
      #   {
      #     ok: true,
      #     results: [
      #       { model_id: "...", model: "...", ttft_ms: 812, ok: true },
      #       { model_id: "...", model: "...", ok: false, error: "timeout" },
      #       ...
      #     ]
      #   }
      def api_benchmark_session_models(session_id, _req, res)
        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        # Snapshot the models list — @agent_config.models is a shared reference
        # that the user might mutate from the settings panel during the test;
        # a shallow dup is enough since we only read string fields below.
        models = Array(@agent_config.models).dup
        return json_response(res, 200, { ok: true, results: [] }) if models.empty?

        # Kick off one thread per model. We deliberately cap per-request wall
        # time inside each thread via a Faraday timeout so a single dead model
        # can't block the response. The outer join uses a generous ceiling
        # (timeout + small buffer) as a last-resort safety net.
        per_model_timeout = 15
        threads = models.map do |m|
          Clacky::ThreadRegistry.spawn(name: "benchmark-model") do
            Thread.current.report_on_exception = false
            benchmark_single_model(m, per_model_timeout)
          end
        end

        results = threads.map do |t|
          if t.join(per_model_timeout + 3)
            t.value rescue { ok: false, error: "thread failed" }
          else
            t.kill
            { ok: false, error: "Request timed out" }
          end
        end

        json_response(res, 200, { ok: true, results: results })
      rescue => e
        Clacky::Logger.error("[benchmark] #{e.class}: #{e.message}", error: e)
        json_response(res, 500, { error: e.message })
      end

      # Runs one speed-test request against a single model config hash and
      # returns a result row for api_benchmark_session_models. Pure function —
      # no shared state — so it's safe to call from worker threads.
      private def benchmark_single_model(model_cfg, timeout_sec)
        model_id   = model_cfg["id"].to_s
        model_name = model_cfg["model"].to_s
        base       = { model_id: model_id, model: model_name }

        client = Clacky::Client.new(
          model_cfg["api_key"].to_s,
          base_url:         model_cfg["base_url"].to_s,
          model:            model_name,
          anthropic_format: model_cfg["anthropic_format"] || false,
          api_format:       model_cfg["api_format"],
          read_timeout:     timeout_sec
        )

        # Override Faraday timeouts via a short-lived env var isn't ideal;
        # instead we rely on test_connection's own network path and wrap
        # the call in Timeout as a last line of defence. Most providers
        # respond within 2-3s for a 16-token reply.
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result = nil
        begin
          Timeout.timeout(timeout_sec) { result = client.test_connection(model: model_name) }
        rescue Timeout::Error
          return base.merge(ok: false, error: "timeout after #{timeout_sec}s")
        end
        t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        if result && result[:success]
          base.merge(ok: true, ttft_ms: ((t1 - t0) * 1000).round)
        else
          base.merge(ok: false, error: (result && result[:error]).to_s[0, 200])
        end
      rescue => e
        base.merge(ok: false, error: "#{e.class}: #{e.message}"[0, 200])
      end


      def api_change_session_working_dir(session_id, req, res)
        body = parse_json_body(req)
        new_dir = body["working_dir"].to_s.strip

        return json_response(res, 400, { error: "working_dir is required" }) if new_dir.empty?
        return json_response(res, 404, { error: "Session not found" }) unless @registry.ensure(session_id)

        # Expand ~ to home directory
        expanded_dir = File.expand_path(new_dir)

        # Auto-create the directory if it doesn't exist yet.
        FileUtils.mkdir_p(expanded_dir)

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        
        # Change the agent's working directory
        agent.change_working_dir(expanded_dir)
        
        # Persist the change
        @session_manager.save(agent.to_session_data(updated_at: Time.now))
        
        # Broadcast update to all clients
        broadcast_session_update(session_id)
        
        json_response(res, 200, { ok: true, working_dir: expanded_dir })
      rescue => e
        json_response(res, 500, { error: e.message })
      end

      def api_fork_session(session_id, req, res)
        fork_data = @session_manager.fork(session_id)
        return json_response(res, 404, { error: "Session not found" }) unless fork_data

        fork_id = fork_data[:session_id]
        broadcast_session_update(fork_id, created: true)
        json_response(res, 201, { session: @registry.snapshot(fork_id) })
      end

      # POST /api/archive/sessions/delete — soft-deletes into the recycle bin.
      # With `session_ids`, only those still-archived chats go; without a body,
      # the whole archive (the page is paged, so only the server can list it).
      # An explicit empty list is rejected so "matches nothing" never means "all".
      def api_archive_sessions_delete(req, res)
        body = parse_json_body(req)
        ids  = @registry.list(archived: true).map { |s| s[:id] }

        if !body.is_a?(Hash) || body.key?("session_ids")
          raw       = body.is_a?(Hash) ? body["session_ids"] : nil
          requested = raw.is_a?(Array) ? raw.map { |id| id.to_s.strip }.reject(&:empty?) : []
          return json_response(res, 400, { ok: false, error: "session_ids must not be empty" }) if requested.empty?

          ids &= requested
        end

        # `list` just read these ids off disk, so skip the per-id existence
        # probe — `load` re-parses every session file for each call.
        ids.each { |session_id| soft_delete_session!(session_id, on_disk: true) }

        json_response(res, 200, { ok: true, deleted_count: ids.size })
      end

      def api_delete_session(session_id, res)
        # A session exists if it's either in the runtime registry OR on disk.
        # Old sessions that were never restored into memory this server run
        # (e.g. shown via "load more" in the WebUI list) are disk-only — we
        # must still be able to delete them. Previously this endpoint only
        # consulted @registry and returned 404 for disk-only sessions,
        # causing the "can't delete old sessions" bug.
        return json_response(res, 404, { error: "Session not found" }) unless soft_delete_session!(session_id)

        json_response(res, 200, { ok: true })
      end

      # Move one session to the recycle bin and tell everyone who can see it.
      # Returns false when the session is unknown — neither live nor on disk.
      #
      # `on_disk` skips the existence probe for callers that already scanned the
      # disk themselves: `SessionManager#load` re-parses every session file until
      # it finds a match, which is far too expensive to run per id in a bulk path.
      private def soft_delete_session!(session_id, on_disk: nil)
        in_registry = @registry.exist?(session_id)
        on_disk     = !@session_manager.load(session_id).nil? if on_disk.nil?
        return false unless in_registry || on_disk

        # Registry delete is best-effort — only meaningful when the session is
        # actually live (cancels idle timer, interrupts the agent thread). For
        # disk-only sessions this is a no-op and returns false, which is fine and
        # no longer blocks the disk cleanup below.
        @registry.delete(session_id) if in_registry

        # Soft-delete: move session to trash instead of permanently destroying it.
        @session_manager.soft_delete(session_id) if on_disk

        # Notify any still-connected clients (mainly matters when the session was
        # live, but harmless otherwise) so other tabs drop the row too.
        broadcast(session_id, { type: "session_deleted", session_id: session_id })
        unsubscribe_all(session_id)
        true
      end

      # Export a session bundle as a .zip download containing:
      #   - session.json          (always)
      #   - chunk-*.md            (0..N archived conversation chunks)
      #   - logs/clacky-YYYY-MM-DD.log  (today's logger file, if present)
      # Useful for debugging — user clicks "download" in the WebUI status bar
      # and we can ask them to attach the zip to a bug report.
      def api_export_session(session_id, res)
        bundle = @session_manager.files_for(session_id)
        unless bundle
          return json_response(res, 404, { error: "Session not found" })
        end

        require "zip"

        short_id = bundle[:session][:session_id].to_s[0..7]
        # Build the zip entirely in memory — session files are small (< few MB).
        buffer = Zip::OutputStream.write_buffer do |zos|
          zos.put_next_entry("session.json")
          zos.write(File.binread(bundle[:json_path]))

          bundle[:chunks].each do |chunk_path|
            # Preserve original chunk filename so the ordering (chunk-1.md, chunk-2.md, ...) is clear.
            zos.put_next_entry(File.basename(chunk_path))
            zos.write(File.binread(chunk_path))
          end

          write_work_debug_bundle(zos, bundle[:session][:session_id])

          log_path = Clacky::Logger.current_log_file
          if log_path && File.exist?(log_path)
            zos.put_next_entry("logs/#{File.basename(log_path)}")
            zos.write(File.binread(log_path))
          end
        end
        buffer.rewind
        data = buffer.read

        filename = "clacky-session-#{short_id}.zip"
        res.status = 200
        res.content_type = "application/zip"
        res["Content-Disposition"] = %(attachment; filename="#{filename}")
        res["Access-Control-Allow-Origin"] = "*"
        # Force a fresh copy each time — debugging sessions get new chunks over time.
        res["Cache-Control"] = "no-store"
        res.body = data
      rescue => e
        Clacky::Logger.error("Session export failed: #{e.message}") if defined?(Clacky::Logger)
        json_response(res, 500, { error: "Export failed: #{e.message}" })
      end

      private def write_work_debug_bundle(zos, session_id)
        snapshot = @work_service&.debug_snapshot(session_id)
        return if !snapshot || snapshot["cards"].empty?

        sessions = snapshot["cards"].map { |card| card["session_id"] }.uniq.map do |worker_id|
          entry = { "session_id" => worker_id }
          if worker_id == session_id
            entry.merge("path" => "session.json", "status" => "included")
          else
            bundle = @session_manager.files_for(worker_id)
            # files_for accepts prefixes; debug associations must be exact.
            if bundle && bundle[:session][:session_id] == worker_id
              prefix = "work/sessions/#{URI.encode_www_form_component(worker_id)}/"
              begin
                files = [["session.json", File.binread(bundle[:json_path])]]
                bundle[:chunks].each { |path| files << [File.basename(path), File.binread(path)] }
                files.each do |name, content|
                  zos.put_next_entry(prefix + name)
                  zos.write(content)
                end
                entry.merge("path" => prefix + "session.json", "status" => "included")
              rescue Errno::ENOENT
                entry.merge("status" => "missing")
              end
            else
              entry.merge("status" => "missing")
            end
          end
        end
        manifest = {
          "session_id" => session_id,
          "work" => snapshot["cards"].map { |card| card.slice("id", "session_id", "owner_session_id", "revision") },
          "sessions" => sessions
        }
        { "manifest" => manifest, "cards" => snapshot["cards"], "events" => snapshot["events"] }.each do |name, data|
          zos.put_next_entry("work/#{name}.json")
          zos.write(JSON.pretty_generate(data))
        end
      end

      # ── WebSocket ─────────────────────────────────────────────────────────────

      def websocket_upgrade?(req)
        req["Upgrade"]&.downcase == "websocket"
      end

      # Hijacks the TCP socket from WEBrick and upgrades it to WebSocket.
      def handle_websocket(req, res)
        socket = req.instance_variable_get(:@socket)

        # Server handshake — parse the upgrade request
        handshake = WebSocket::Handshake::Server.new
        handshake << build_handshake_request(req)
        unless handshake.finished? && handshake.valid?
          Clacky::Logger.warn("WebSocket handshake invalid")
          return
        end

        # Send the 101 Switching Protocols response
        socket.write(handshake.to_s)

        version  = handshake.version
        incoming = WebSocket::Frame::Incoming::Server.new(version: version)
        conn     = WebSocketConnection.new(socket, version)

        on_ws_open(conn)

        begin
          buf = String.new("", encoding: "BINARY")
          loop do
            chunk = socket.read_nonblock(4096, buf, exception: false)
            case chunk
            when :wait_readable
              IO.select([socket], nil, nil, 30)
            when nil
              break  # EOF
            else
              incoming << chunk.dup
              while (frame = incoming.next)
                case frame.type
                when :text
                  on_ws_message(conn, frame.data)
                when :binary
                  on_ws_message(conn, frame.data)
                when :ping
                  conn.send_raw(:pong, frame.data)
                when :close
                  conn.send_raw(:close, "")
                  break
                end
              end
            end
          end
        rescue IOError, Errno::ECONNRESET, Errno::EPIPE, Errno::EBADF
          # Client disconnected or socket became invalid
        ensure
          on_ws_close(conn)
          socket.close rescue nil
        end

        # Tell WEBrick not to send any response (we handled everything)
        res.instance_variable_set(:@header, {})
        res.status = -1
      rescue => e
        Clacky::Logger.error("WebSocket handler error: #{e.class}: #{e.message}")
      end

      # Build a raw HTTP request string from WEBrick request for WebSocket::Handshake::Server
      private def build_handshake_request(req)
        lines = ["#{req.request_method} #{req.request_uri.request_uri} HTTP/1.1\r\n"]
        req.each { |k, v| lines << "#{k}: #{v}\r\n" }
        lines << "\r\n"
        lines.join
      end

      def on_ws_open(conn)
        @ws_mutex.synchronize { @all_ws_conns << conn }
        # Client will send a "subscribe" message to bind to a session
      end

      def on_ws_message(conn, raw)
        msg = JSON.parse(raw)
        type = msg["type"]

        # WS frames carry the language because the handshake cannot. Thread#[]
        # is fiber-local, which suffices because each connection owns a thread;
        # a frame without a usable `lang` keeps this connection's last value.
        # HTTP requests, by contrast, reset it per request.
        lang = Clacky::I18n.normalize(msg["lang"])
        Thread.current[:lang] = lang if lang

        case type
        when "subscribe"
          session_id = msg["session_id"]
          if @registry.ensure(session_id)
            conn.stream_assistant_text = msg["stream"] == true
            conn.session_id = session_id
            subscribe(session_id, conn)
            conn.send_json(type: "subscribed", session_id: session_id)
            conn.send_json(type: "input_behavior", value: @agent_config.input_behavior)
            queued_agent = @registry.get(session_id)&.dig(:agent)
            conn.send_json(type: "input_queue", session_id: session_id, entries: queued_agent.pending_inputs) if queued_agent
            # Push a fresh snapshot so a reconnecting tab sees the true current
            # status (it may have missed session_update events while offline).
            if (snap = @registry.snapshot(session_id))
              conn.send_json(type: "session_update", session: snap)
            end
            # If a shell command is still running, replay progress + buffered stdout
            # to the newly subscribed tab so it sees the live state it may have missed.
            @registry.with_session(session_id) { |s| s[:ui]&.replay_live_state }
          else
            conn.send_json(type: "error", message: "Session not found: #{session_id}")
          end

        when "input_behavior"
          mode = msg["value"]
          raise ArgumentError, "Invalid input behavior" unless %w[queue interrupt steer].include?(mode)
          @agent_config.input_behavior = mode
          @agent_config.save
          broadcast_all(type: "input_behavior", value: mode)

        when "edit_pending_input"
          session_id = msg["session_id"] || conn.session_id
          @registry.get(session_id)&.dig(:agent)&.edit_pending_input(msg["id"], msg["content"].to_s)

        when "remove_pending_input"
          session_id = msg["session_id"] || conn.session_id
          @registry.get(session_id)&.dig(:agent)&.remove_pending_input(msg["id"])

        when "steer_pending_input"
          session_id = msg["session_id"] || conn.session_id
          agent = @registry.get(session_id)&.dig(:agent)
          unless agent&.steer_pending_input(msg["id"], expected_task_id: msg["task_id"])
            broadcast(session_id, { type: "input_queue_notice", session_id: session_id, key: "chat.input.guidanceRejected" })
          end

        when "unsteer_pending_input"
          session_id = msg["session_id"] || conn.session_id
          @registry.get(session_id)&.dig(:agent)&.unsteer_pending_input(msg["id"])

        when "send_pending_input"
          session_id = msg["session_id"] || conn.session_id
          send_pending_input(session_id, msg["id"])

        when "edit_message"
          session_id = msg["session_id"] || conn.session_id
          handle_edit_message(session_id, msg["content"].to_s, msg["created_at"].to_s)

        when "message"
          session_id = msg["session_id"] || conn.session_id
          # Merge legacy images array into files as { data_url:, name:, mime_type: } entries
          raw_images = (msg["images"] || []).map do |data_url|
            { "data_url" => data_url, "name" => "image.jpg", "mime_type" => "image/jpeg" }
          end
          handle_user_message(session_id, msg["content"].to_s, (msg["files"] || []) + raw_images, references: msg["references"] || [])

        when "feedback_intervene"
          session_id = msg["session_id"] || conn.session_id
          session = @registry.get(session_id)
          if session&.dig(:ui)&.intervene_feedback(msg["request_id"])
            # Finish the handoff before processing the next message on this connection.
            # An immediate submission then uses the ordinary awaiting-feedback path.
            session[:thread]&.join
          end

        when "confirmation"
          session_id = msg["session_id"] || conn.session_id
          deliver_confirmation(session_id, msg["id"], msg["result"])

        when "interrupt"
          session_id = msg["session_id"] || conn.session_id
          interrupt_session(session_id)

        when "list_sessions"
          groups   = @registry.group_stats_all
          page     = @registry.list(limit: 11, exclude_type: SessionManager::GROUPED_SOURCES, exclude_project: true)
          # The sidebar's first page is capped at 10 rows total: pinned first,
          # non-pinned fill the remainder. Pinned sessions must never be
          # truncated — `page.first(10)` dropped the oldest pins once more than
          # 10 sessions were pinned.
          pinned_part, non_pinned_part = page.partition { |s| s[:pinned] }
          non_pinned_limit = [10 - pinned_part.size, 0].max
          has_more = non_pinned_part.size > non_pinned_limit
          non_pinned_part = non_pinned_part.first(non_pinned_limit)
          next_cursor = non_pinned_part.last&.dig(:cursor)
          all_sessions = pinned_part + non_pinned_part
          projects = @project_manager.all
          if projects.any?
            project_ids = projects.map { |p| p[:id] }
            project_sessions = project_ids.flat_map do |pid|
              @registry.list(project_id: pid)
            end
            # Deduplicate: project sessions that are already in the first page
            # will be replaced by the enriched version from `all_sessions`.
            paged_ids = all_sessions.map { |s| s[:id] }.to_set
            all_sessions += project_sessions.reject { |s| paged_ids.include?(s[:id]) }
          end
          conn.send_json(type: "session_list", sessions: all_sessions, has_more: has_more, next_cursor: next_cursor,
                         groups: groups, projects: projects)

        when "run_task"
          # Client sends this after subscribing to guarantee it's ready to receive
          # broadcasts before the agent starts executing.
          session_id = msg["session_id"] || conn.session_id
          start_pending_task(session_id)

        when "ping"
          conn.send_json(type: "pong")

        else
          extension = Clacky::ApiExtension.ws_extension_for(type)
          unless extension && extension.on_ws_event(conn, msg)
            conn.send_json(type: "error", message: "Unknown message type: #{type}")
          end
        end
      rescue JSON::ParserError => e
        conn.send_json(type: "error", message: "Invalid JSON: #{e.message}")
      rescue => e
        Clacky::Logger.error("[on_ws_message] #{e.class}: #{e.message}\n#{e.backtrace.first(10).join("\n")}")
        conn.send_json(type: "error", message: e.message)
      end

      def on_ws_close(conn)
        @ws_mutex.synchronize { @all_ws_conns.delete(conn) }
        unsubscribe(conn)
        Clacky::ApiExtension.registry.each_value do |extension|
          begin
            extension.on_ws_close(conn)
          rescue StandardError => e
            Clacky::Logger.error("Extension WebSocket close error", ext: extension.ext_id, error: e)
          end
        end
      end

      # ── Session actions ───────────────────────────────────────────────────────

      def handle_edit_message(session_id, content, created_at)
        session = @registry.get(session_id)
        return unless session
        return if session[:status] == :running

        agent = session[:agent]
        return unless agent

        if agent.history.respond_to?(:truncate_from_created_at) && !created_at.to_s.empty?
          agent.history.truncate_from_created_at(created_at)
        end

        handle_user_message(session_id, content)
      end

      private def send_pending_input(session_id, id)
        session = @registry.get(session_id)
        agent = session&.dig(:agent)
        # Claim before interrupting: an already consumed or double-clicked ID is a no-op.
        entry = agent&.remove_pending_input(id, for_execution: true)
        return unless entry

        started = false
        continuation = false
        begin
          if session[:status] == :running
            interrupt_session(session_id, reason: :replacement)
            worker = session[:thread]
            if worker && !worker.join(2)
              broadcast(session_id, { type: "input_queue_notice", session_id: session_id, key: "chat.input.stoppingDelayed" })
              return
            end
            continuation = true
          end
          started = run_agent_task(session_id, agent) { agent.run_pending_input(entry, continuation: continuation) }
        ensure
          # A concurrency-limit rejection must not discard the user's input.
          agent.restore_pending_input(entry) unless started
        end
      end

      def handle_user_message(session_id, content, files = [], references: [])
        return unless @registry.exist?(session_id)

        session = @registry.get(session_id)
        mode = @agent_config.input_behavior
        queued = false
        queued_created_at = nil
        @registry.with_session(session_id) do |s|
          if s[:status] == :running && %w[queue steer].include?(mode)
            queued_created_at = Time.now.to_f
            s[:agent].enqueue_input(content, delivery: mode.to_sym, files: files, reference_contexts: build_reference_contexts(references), created_at: queued_created_at)
            queued = true
          end
        end
        if queued
          # The frontend renders the bubble optimistically; tell it to retract
          # the bubble — the message now lives in the queue panel and will be
          # re-rendered by run_pending_input on delivery.
          broadcast(session_id, { type: "input_enqueued", session_id: session_id, created_at: queued_created_at })
          return
        end

        # If session is running, interrupt it first (mimics CLI behavior)
        if session[:status] == :running
          interrupt_session(session_id, reason: :replacement)

          # A replacement must not race the old worker on shared history or
          # tool execution. Retain the input if cooperative shutdown is slow.
          old_thread = nil
          @registry.with_session(session_id) { |s| old_thread = s[:thread] }
          if old_thread && !old_thread.join(2)
            retained_created_at = Time.now.to_f
            session[:agent].enqueue_input(content, files: files, reference_contexts: build_reference_contexts(references), created_at: retained_created_at)
            broadcast(session_id, { type: "input_enqueued", session_id: session_id, created_at: retained_created_at })
            broadcast(session_id, { type: "input_queue_notice", session_id: session_id, key: "chat.input.stoppingDelayed" })
            return
          end
        end

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        return unless agent

        # Auto-name the session from the first user message (before agent starts running).
        # Skip if the name looks like it was set by the user (not a system-generated "Session N").
        if agent.history.empty? && agent.name.match?(/\ASession \d+\z/)
          auto_name = content.gsub(/\s+/, " ").strip[0, 80]
          auto_name += "…" if content.strip.length > 80
          agent.rename(auto_name)
          broadcast(session_id, { type: "session_renamed", session_id: session_id, name: auto_name })
        end

        # Broadcast user message through web_ui so channel subscribers (飞书/企微) receive it.
        # created_at is shared with agent.run so the history entry and the bubble use the same value.
        msg_created_at = Time.now.to_f
        web_ui = nil
        @registry.with_session(session_id) { |s| web_ui = s[:ui] }
        # Resolve the slash command once here so the realtime broadcast carries the
        # confirmed skill name (matched against the authoritative skill registry).
        # agent.run re-resolves internally for dispatch; the broadcast only needs
        # the flag for the UI to highlight a valid /command. The display name is
        # resolved against the client's language, falling back to the process
        # environment, so a zh client gets the Chinese name.
        skill_command = agent.parse_skill_command(content)
        skill_command_display = if skill_command[:found] && skill_command[:skill]
                                  skill_command[:skill].display_name(Clacky::I18n.locale)
                                end
        # Pass the uploaded files through to the realtime broadcast so images and
        # attachments render in the bubble immediately. agent.run later appends the
        # authoritative display_files to history — but only after vision/OCR
        # processing finishes, which can take seconds. Without the preview here, a
        # page refresh inside that window shows the message without its image (the
        # "need to refresh several times before the image appears" bug).
        # No `steering` flag: a message reaching this point was never enqueued,
        # so the frontend already rendered its bubble optimistically and only
        # optimistic bubble queued for its created_at stamp.
        web_ui&.show_user_message(content, created_at: msg_created_at, source: :web, files: Array(files),
                                  references: Array(references),
                                  skill_command: skill_command[:found] ? skill_command[:skill_name] : nil,
                                  skill_command_display: skill_command_display)

        # File references are now handled inside agent.run — injected as a system_injected
        # message after the user message, so replay_history skips them automatically.
        run_agent_task(session_id, agent) do
          # Start the progress card inside the task: run_agent_task returns early when
          # the concurrency cap is hit, and posting beforehand would strand the card at
          # "Thinking..." forever. A web-originated turn bound to an IM channel gets a
          # card too, so tools/narration render like a native IM turn (#603).
          @channel_manager.channel_ui_for_session(session_id)&.start_task(reply_to: nil)
          agent.run(content, files: files, created_at: msg_created_at, reference_contexts: build_reference_contexts(references))
        end
      end

      # Build context blocks for non-file @mention references. Each reference is
      # { "type" => ..., ...payload } — dispatch on type so new reference kinds
      # (e.g. branch diff, browser snapshot) only add a `when` branch here.
      private def build_reference_contexts(references)
        Array(references).filter_map do |ref|
          next ref if ref.is_a?(String)
          next unless ref.is_a?(Hash)
          context = case (ref[:type] || ref["type"]).to_s
                    when "session" then build_session_reference_context(ref)
                    when "quote" then build_quote_reference_context(ref)
                    end
          metadata = ref.reject { |key, _| key.to_s == "context" }
          context ? metadata.merge(context: context) : metadata
        end
      end

      # Resolve a past-chat reference into a lightweight pointer for the LLM:
      # the session name + ID + on-disk file path, no transcript inlined.
      private def build_session_reference_context(ref)
        session_id = (ref[:session_id] || ref["session_id"]).to_s
        return nil if session_id.empty?

        name = (ref[:name] || ref["name"]).to_s
        name = session_id if name.empty?

        lines = ["[Referenced conversation: #{name}]", "Session ID: #{session_id}"]
        files = @session_manager.files_for(session_id)
        lines << "Session file: #{files[:json_path]}" if files && files[:json_path]

        lines.join("\n")
      end

      # A quote reference is a passage the user selected out of an earlier
      # message. The excerpt is the whole point of the reference, so inline it
      # verbatim — no file pointer, nothing for the model to go fetch.
      private def build_quote_reference_context(ref)
        text = (ref[:text] || ref["text"]).to_s.strip
        return nil if text.empty?

        label = (ref[:label] || ref["label"]).to_s.strip
        header = label.empty? ? "[Quoted excerpt from this conversation]" :
                                "[Quoted excerpt from this conversation: #{label}]"
        [header, text].join("\n")
      end

      def deliver_confirmation(session_id, conf_id, result)
        ui = nil
        @registry.with_session(session_id) { |s| ui = s[:ui] }
        ui&.deliver_confirmation(conf_id, result)
      end

      # Interrupt a running agent session.
      #
      # Thread#raise is best-effort: it unblocks most pure-Ruby waits and
      # Faraday reads, but can't reach a thread stuck in a C-extension syscall
      # until that syscall returns. We raise once and return immediately.
      #
      # Replacement callers must wait for the old worker to exit before
      # starting more work. Epoch fencing remains a secondary guard against
      # stale status updates; it cannot undo a tool's filesystem side effects.
      def interrupt_session(session_id, reason: :user)
        @registry.with_session(session_id) do |s|
          s[:idle_timer]&.cancel
          thread = s[:thread]
          next unless thread&.alive?

          Clacky::Logger.info("[interrupt] session=#{session_id} raise")
          begin
            thread[:interrupt_reason] = reason
            thread.raise(Clacky::AgentInterrupted, "Interrupted by user")
          rescue ThreadError => e
            Clacky::Logger.warn("[interrupt] raise failed: #{e.message}")
          end
        end
      end

      # Shared submission path for host services and extensions. Execution and
      # presentation happen only after admission, on the session's owning thread.
      # display_message supplies the same friendly input for live display and replay.
      # around_execution, when supplied by a host service, wraps the admitted
      # execution on its owning thread (e.g. generation fencing and receipts).
      def run_session_task(session_id, prompt, display_message: nil, reference_contexts: nil, background: false, &around_execution)
        return unless @registry.exist?(session_id)

        agent = nil
        web_ui = nil
        @registry.with_session(session_id) do |s|
          agent = s[:agent]
          web_ui = s[:ui]
        end
        return unless agent

        run_agent_task(session_id, agent, background: background) do
          execute = lambda do
            # Same value for the broadcast bubble and the history entry, so the
            # client dedups the replayed message by created_at instead of
            # rendering it twice.
            message_created_at = display_message ? Time.now.to_f : nil
            display_options = { source: :web }
            display_options[:created_at] = message_created_at if message_created_at
            visible_references = Array(reference_contexts).select { |ref| ref.is_a?(Hash) }.map { |ref| ref.reject { |key, _| key.to_s == "context" } }
            display_options[:references] = visible_references unless visible_references.empty?
            web_ui&.show_user_message(display_message, **display_options) if display_message
            options = { display_text: display_message }
            options[:created_at] = message_created_at if message_created_at
            options[:reference_contexts] = build_reference_contexts(reference_contexts) if reference_contexts
            agent.run(prompt, **options)
          end
          around_execution ? around_execution.call(execute, agent) : execute.call
        end
      end

      # Start the pending task for a session.
      # Called when the client sends "run_task" over WS — by that point the
      # client has already subscribed, so every broadcast will be delivered.
      def start_pending_task(session_id)
        return unless @registry.exist?(session_id)

        session = @registry.get(session_id)
        prompt          = session[:pending_task]
        working_dir     = session[:pending_working_dir]
        display_message = session[:pending_display_message]
        cron_task       = session[:pending_cron_task]
        return unless prompt  # nothing pending

        # Clear the pending fields so a re-connect doesn't re-run
        @registry.update(session_id, pending_task: nil, pending_working_dir: nil, pending_display_message: nil, pending_cron_task: nil)

        agent = nil
        @registry.with_session(session_id) { |s| agent = s[:agent] }
        return unless agent

        # Surface a user message on screen before the agent starts thinking, so
        # programmatically-submitted tasks (e.g. meeting summarization) don't
        # appear as a thinking spinner with no preceding message. When a short
        # display_message is provided we show that instead of the full prompt.
        # created_at is shared with agent.run so the broadcast bubble and the
        # history entry carry the same value and the client dedups on replay.
        message_created_at = display_message ? Time.now.to_f : nil
        if display_message
          web_ui = nil
          @registry.with_session(session_id) { |s| web_ui = s[:ui] }
          web_ui&.show_user_message(display_message, source: :web, created_at: message_created_at)
        end

        run_options = { display_text: display_message }
        run_options[:created_at] = message_created_at if message_created_at
        run_agent_task(session_id, agent) do
          if cron_task
            @scheduler.track_run(cron_task, session_id, trigger: :manual) { agent.run(prompt, **run_options) }
          else
            agent.run(prompt, **run_options)
          end
        end
      end

      # Interrupt every running agent thread and persist its session state.
      private def interrupt_all_agents
        return unless @registry && @session_manager

        # Stop idle compression first: an in-flight compression must fully roll
        # back (or complete) before the worker is killed, otherwise a hot
        # restart's SIGKILL can leave a chunk file on disk whose chunk_path
        # never made it into session.json (history vanishes on replay).
        @registry.shutdown_all_idle_timers

        # Interrupt every live agent, then join them in parallel. Agents are
        # cooperative (stream callbacks, sleep slices), so a single 2s join
        # covers all of them — serial joins would multiply the shutdown time
        # by the number of concurrent tasks.
        live = []
        @registry.each_live_agent do |id, agent, thread|
          next unless thread&.alive?
          begin
            thread.raise(Clacky::AgentInterrupted, "Worker shutting down")
            live << [id, agent, thread]
            Clacky::Logger.info("[shutdown] interrupted session=#{id}")
          rescue => e
            Clacky::Logger.error("[shutdown] interrupt failed for session=#{id}: #{e.message}")
          end
        end
        live.each { |_id, _agent, thread| thread.join(AGENT_INTERRUPT_JOIN_SECONDS) }
        live.each do |id, agent, _thread|
          @session_manager.save(agent.to_session_data(status: :interrupted, updated_at: Time.now))
        end
      end

      # Run an agent task in a background thread, handling status updates,
      # session persistence, and idle compression timer lifecycle.
      # Yields to the caller to perform the actual agent.run call.
      # Shared error bookkeeping for a task that raised (primary or queued).
      # epoch may be nil when called from the outer rescue (status is written
      # only if this worker still owns the epoch).
      private def report_task_error(session_id, agent, e, web_ui, epoch: nil)
        code = e.is_a?(Clacky::InsufficientCreditError) ? e.error_code : nil
        top_up_url = nil
        if e.is_a?(Clacky::InsufficientCreditError) && e.provider_id
          preset = Clacky::Providers::PRESETS[e.provider_id]
          top_up_url = preset && preset["website_url"]
        elsif e.respond_to?(:action_url) && e.action_url
          top_up_url = e.action_url
        end
        user_message = e.respond_to?(:display_message) && e.display_message ? e.display_message : e.message
        raw_message  = e.respond_to?(:raw_message) ? e.raw_message : nil
        updated = if epoch
          @registry.update_if_epoch(session_id, epoch, status: :error, error: user_message, error_code: code, top_up_url: top_up_url, raw_message: raw_message)
        else
          @registry.update(session_id, status: :error, error: user_message, error_code: code, top_up_url: top_up_url, raw_message: raw_message)
        end
        return unless updated
        broadcast_session_update(session_id)
        agent.record_error_event(user_message, code: code, top_up_url: top_up_url, raw_message: raw_message)
        web_ui&.show_error(user_message, code: code, top_up_url: top_up_url, raw_message: raw_message)
        @session_manager.save(agent.to_session_data(status: :error, error_message: user_message, raw_message: raw_message, updated_at: Time.now))
      end

      private def run_agent_task(session_id, agent, background: false, &task)
        # Admission must be atomic across user messages and coordinator wakeups.
        (@task_admission_mutex ||= Mutex.new).synchronize do
          session = @registry.get(session_id)
          return unless session
          if session[:status] == :running || (background && session[:thread]&.alive?)
            unless background
              broadcast(session_id, { type: "error", session_id: session_id,
                                      message: "Session is busy; please send your message again." })
            end
            return
          end
          launch_agent_task(session_id, agent, &task)
        end
      end

      private def launch_agent_task(session_id, agent, &task)
        if @registry.running_full?
          broadcast(session_id, { type: "error", session_id: session_id,
                                  message: "Too many concurrent tasks (max #{@registry.max_running_agents}), please try again later" })
          return
        end

        idle_timer = nil
        @registry.with_session(session_id) { |s| idle_timer = s[:idle_timer] }

        # Cancel any pending idle compression before starting a new task
        idle_timer&.cancel

        # Claim a fresh epoch and mark running atomically-ish. The epoch
        # fences this task against an interrupted-but-not-yet-dead predecessor:
        # the old thread compares its epoch before writing status or
        # broadcasting and silently drops anything once superseded. Without
        # this a slow old thread could overwrite :running back to :idle (or
        # close the new task's sockets), leaving the UI stuck "running".
        #
        # Marked running BEFORE evict_excess_idle! — otherwise this session
        # (still :idle here) can be evicted from the registry along with
        # other idle agents, breaking subsequent status updates and any
        # follow-up handle_user_message (which would early-return on
        # @registry.exist? == false).
        epoch = @registry.claim_epoch(session_id)
        @registry.update(session_id, status: :running)

        # evict_excess_idle! serializes + writes 1 file per evicted session
        # (can be 5+ on first message after a restart when restore_from_disk
        # warmed up many idles). Running it inline added multi-second latency
        # to the first user message. Run it off the request path; eviction
        # is a memory-pressure relief, not a correctness requirement for
        # starting this task.
        Clacky::ThreadRegistry.spawn(name: "evict-excess-idle") { @registry.evict_excess_idle! }

        broadcast_session_update(session_id)

        locale = Clacky::I18n.locale
        thread = Clacky::ThreadRegistry.spawn(name: "agent-task:#{session_id}") do
          Thread.current[:lang] = locale
          Thread.current[:task_epoch] = epoch
          run_result = nil
          awaiting = false
          web_ui = nil
          owns_epoch = true
          interrupted = false
          current = task
          pending = nil
          failed = false
          loop do
            begin
              run_result = current.call
            rescue Clacky::AgentInterrupted
              # Channel-queued group messages continue draining after a /stop;
              # web queue semantics stay unchanged (no drain on interrupt).
              interrupted = true
              run_result = { status: :interrupted }
            rescue StandardError => e
              raise e if @registry.current_epoch(session_id).to_i != epoch.to_i
              web_ui = nil
              @registry.with_session(session_id) { |s| web_ui = s[:ui] }
              report_task_error(session_id, agent, e, web_ui, epoch: epoch)
              interrupted = false
              run_result = { status: :error }
              # A failed task must keep draining channel-queued group messages;
              # the error was already reported, so only run the queue check.
              failed = true
            end
            owns_epoch = @registry.current_epoch(session_id).to_i == epoch.to_i
            break unless owns_epoch
            unless failed
              @session_manager.save(agent.to_session_data(status: interrupted ? :interrupted : :success, updated_at: Time.now))
            end
            pending = nil
            @registry.with_session(session_id) do |s|
              owns_epoch = s[:epoch].to_i == epoch.to_i
              next unless owns_epoch
              web_ui = s[:ui]
              awaiting = run_result.is_a?(Hash) && run_result[:awaiting_user_feedback]
              # Channel-queued (group chat) messages keep draining after every
              # outcome — success, error or /stop — so one person's failure or
              # interruption cannot strand everyone else's queued question.
              # Web entries keep their existing semantics: drained only when the
              # task completed successfully.
              completed = Agent.task_completed?(run_result)
              if !awaiting && agent.respond_to?(:take_pending_channel_input)
                channel_pending = agent.take_pending_channel_input
                pending = channel_pending if channel_pending
              end
              if pending.nil? && completed
                pending = agent.take_pending_input
              end
              # A failed task already carries status :error from
              # report_task_error; do not overwrite it with :idle when the
              # queue is empty.
              if pending.nil? && !failed
                s[:status] = awaiting ? :awaiting_feedback : :idle
                s[:error] = nil
              end
            end
            break unless owns_epoch && pending
            interrupted = false
            failed = false
            current = -> { agent.run_pending_input(pending) }
          end
          next unless owns_epoch
          # A failed task is fully finalized by report_task_error (status, UI,
          # persistence). Skip the success bookkeeping below so a failure never
          # triggers task_finished / broadcast_all a second time.
          next if failed
          if interrupted
            # Same bookkeeping as the interrupted branch below: the task
            # snapshot carries this agent's own turns, and a superseding task
            # owns status/UI once the epoch no longer matches.
            next unless @registry.update_if_epoch(session_id, epoch, status: :idle)
            broadcast_session_update(session_id)
            broadcast(session_id, { type: "interrupted", session_id: session_id,
                                    reason: Thread.current[:interrupt_reason] || :user })
            next
          end
          broadcast_session_update(session_id)
          # Transient global signal for the optional task-complete sound. Sent to
          # all clients (broadcast_all) so a browser viewing another session — or
          # with the tab/window in the background — can still chime. Not part of
          # session history: a chime is a live cue, never replayed on refresh.
          # Also fires when awaiting feedback — that is precisely when the user
          # most needs pulling back; the flag lets the client word it differently.
          finished = { type: "task_finished", session_id: session_id, awaiting_feedback: !!awaiting }
          # Carried inline because the client may not have this session in its
          # list yet (cron runs land in another project, and the sidebar is
          # paged), so a client-side lookup by id would come back empty and the
          # toast would lose the session name.
          name = @registry.with_session(session_id) { |s| s[:agent]&.name }
          finished[:session_name] = name unless name.to_s.strip.empty?
          finished[:notify_user] = false if run_result.is_a?(Hash) && run_result[:notify_user] == false
          # Lets clients not viewing this session keep the summary until it is first opened.
          complete = web_ui&.last_complete
          finished[:complete] = complete if complete&.dig(:task_id) && run_result.is_a?(Hash) && complete[:task_id] == run_result[:task_id]
          broadcast_all(finished)
          @session_manager.save(agent.to_session_data(status: :success, updated_at: Time.now))
          # Start idle compression timer now that the agent is idle
          idle_timer&.start
        rescue Clacky::AgentInterrupted
          # Persist the interrupted history snapshot unconditionally: it carries
          # this agent's own turns (including fan-out subagent trails flushed on
          # interrupt), and losing them means a page reload shows nothing of what
          # the subagents did. The epoch fence below still guards status/UI so a
          # superseding task keeps ownership of those.
          @session_manager.save(agent.to_session_data(status: :interrupted, updated_at: Time.now))
          # A superseding task already owns the session — do not touch status
          # or push UI events, they belong to the new epoch now.
          next unless @registry.update_if_epoch(session_id, epoch, status: :idle)
          broadcast_session_update(session_id)
          broadcast(session_id, { type: "interrupted", session_id: session_id,
                                  reason: Thread.current[:interrupt_reason] || :user })
        rescue => e
          # Route error through web_ui so channel subscribers (飞书/企微) receive it too.
          web_ui = nil
          @registry.with_session(session_id) { |s| web_ui = s[:ui] }
          report_task_error(session_id, agent, e, web_ui, epoch: epoch)
        end
        # Register the thread only if we still own the epoch; a faster
        # superseding task may have already replaced it.
        @registry.with_session(session_id) { |s| s[:thread] = thread if s[:epoch].to_i == epoch.to_i }
        thread
      end

      # ── WebSocket subscription management ─────────────────────────────────────

      def subscribe(session_id, conn)
        @ws_mutex.synchronize do
          # Remove conn from any previous session subscription first,
          # so switching sessions never results in duplicate delivery.
          @ws_clients.each_value { |list| list.delete(conn) }
          @ws_clients[session_id] ||= []
          @ws_clients[session_id] << conn unless @ws_clients[session_id].include?(conn)
        end
      end

      def unsubscribe(conn)
        @ws_mutex.synchronize do
          @ws_clients.each_value { |list| list.delete(conn) }
        end
      end

      def unsubscribe_all(session_id)
        @ws_mutex.synchronize { @ws_clients.delete(session_id) }
      end

      # Broadcast an event to all clients subscribed to a session.
      # Dead connections (broken pipe / closed socket / deadline exceeded) are
      # removed automatically. Connections already marked closed are skipped
      # upfront so one sluggish client can't delay delivery to healthy ones.
      def broadcast(session_id, event)
        # Drop events emitted by a superseded agent thread. A thread carrying a
        # :task_epoch only gets through while it still owns the session; an
        # interrupted-but-unwinding old thread (e.g. a late show_progress
        # "done" from an ensure block) is silently dropped so it can't disturb
        # the new task's UI. Threads without :task_epoch (HTTP handlers, the
        # task supervisor itself) are never affected.
        my_epoch = Thread.current[:task_epoch]
        return if my_epoch && @registry.current_epoch(session_id) != my_epoch

        clients = @ws_mutex.synchronize { (@ws_clients[session_id] || []).dup }
        dead = []
        clients.each do |conn|
          if conn.closed?
            dead << conn
            next
          end
          if ["assistant_message_delta", "assistant_message_stream_end"].include?(event[:type])
            next unless conn.respond_to?(:stream_assistant_text) && conn.stream_assistant_text
          end
          dead << conn unless conn.send_json(event)
        end
        return if dead.empty?

        @ws_mutex.synchronize do
          (@ws_clients[session_id] || []).reject! { |conn| dead.include?(conn) }
          @all_ws_conns.reject! { |conn| dead.include?(conn) }
        end
      end

      # Broadcast an event to every connected client (regardless of session subscription).
      # Dead connections are removed automatically.
      def broadcast_all(event)
        clients = @ws_mutex.synchronize { @all_ws_conns.dup }
        dead = []
        clients.each do |conn|
          if conn.closed?
            dead << conn
            next
          end
          dead << conn unless conn.send_json(event)
        end
        return if dead.empty?

        @ws_mutex.synchronize do
          @all_ws_conns.reject! { |conn| dead.include?(conn) }
          @ws_clients.each_value { |list| list.reject! { |conn| dead.include?(conn) } }
        end
      end

      # Broadcast a session_update event to all clients so they can patch their
      # local session list without needing a full session_list refresh. Creation
      # paths set created: true after the initial snapshot is fully persisted so
      # clients can insert the session without treating later updates as new rows.
      def broadcast_session_update(session_id, created: false)
        session = @registry.snapshot(session_id)
        return unless session

        event = { type: "session_update", session: session }
        event[:created] = true if created
        broadcast_all(event)
      end

      # ── Helpers ───────────────────────────────────────────────────────────────

      def default_working_dir
        @agent_config&.default_working_dir || File.expand_path("~/clacky_workspace")
      end

      # Create a session in the registry and wire up Agent + WebUIController.
      # Returns the new session_id.
      # Build a new agent session.
      # @param name [String] display name for the session
      # @param working_dir [String] working directory for the agent
      # @param permission_mode [Symbol] :confirm_all (default, human present) or
      #   :auto_approve (unattended — suppresses ask_user waits)
      def build_session(name:, working_dir: nil, permission_mode: :confirm_all, profile: nil, source: :manual, model_id: nil)
        # Callers that omit profile get the default agent — except for sources
        # that must always run as general (setup / skill / cron), see
        # GENERAL_AGENT_SOURCES.
        if profile.to_s.strip.empty?
          profile = if GENERAL_AGENT_SOURCES.include?(source.to_s.to_sym)
                      Clacky::AgentConfig::DEFAULT_AGENT
                    else
                      resolved_default_agent
                    end
        end
        working_dir ||= default_working_dir
        FileUtils.mkdir_p(working_dir) unless Dir.exist?(working_dir)
        session_id = Clacky::SessionManager.generate_id
        @registry.create(session_id: session_id)

        config = @agent_config.deep_copy
        config.permission_mode = permission_mode

        # Apply model override BEFORE creating the client — otherwise the
        # client is built from the default model entry and may route through
        # the wrong provider (e.g. sending a deepseek-v4-pro request to the
        # Bedrock-format OpenClacky endpoint, which replies "unknown model").
        #
        # We use switch_model_by_id (not a name-based rewrite of
        # current_model["model"]) because:
        #   1. Ids uniquely identify an entry across providers; names can
        #      collide between entries (deepseek vs dsk-deepseek aliases).
        #   2. switch_model_by_id only flips per-session @current_model_id
        #      in the dup'd config — it never mutates the shared @models
        #      array (see AgentConfig#deep_copy's shared-ref contract).
        #      A name rewrite would have leaked into every live session
        #      AND corrupted the on-disk config at next save.
        config.switch_model_by_id(model_id) if model_id

        # Build client from the (possibly overridden) config so api format
        # detection (Bedrock vs OpenAI vs Anthropic) uses the correct model.
        # resolved_api_key keeps subscription sessions working: their rows
        # persist an empty api_key and the token lives in the credential store.
        client = Clacky::Client.new(
          config.resolved_api_key(config.current_model),
          base_url: config.base_url,
          model: config.model_name,
          anthropic_format: config.anthropic_format?,
          api_format: config.api_format
        )

        broadcaster = method(:broadcast)
        ui = WebUIController.new(session_id, broadcaster)
        agent = Clacky::Agent.new(client, config, working_dir: working_dir, ui: ui, profile: profile,
                                  session_id: session_id, source: source)
        @work_service&.attach(agent)
        agent.rename(name) unless name.nil? || name.empty?
        idle_timer = build_idle_timer(session_id, agent)

        @registry.with_session(session_id) do |s|
          s[:agent]      = agent
          s[:ui]         = ui
          s[:idle_timer] = idle_timer
        end

        # Persist an initial snapshot so the session is immediately visible in registry.list
        # (which reads from disk). Without this, new sessions only appear after their first task.
        @session_manager.save(agent.to_session_data(updated_at: Time.now))

        session_id
      end

      # Restore a persisted session from saved session_data (from SessionManager).
      # The agent keeps its original session_id so the frontend URL hash stays valid
      # across server restarts.
      def build_session_from_data(session_data, permission_mode: :confirm_all)
        original_id = session_data[:session_id]

        client = @client_factory.call
        config = @agent_config.deep_copy
        config.permission_mode = permission_mode
        broadcaster = method(:broadcast)
        ui = WebUIController.new(original_id, broadcaster)
        # Restore the agent profile from the persisted session; fall back to "general"
        # for sessions saved before the agent_profile field was introduced.
        profile = session_data[:agent_profile].to_s
        profile = "general" if profile.empty?
        agent = Clacky::Agent.from_session(client, config, session_data, ui: ui, profile: profile)
        @work_service&.attach(agent)
        idle_timer = build_idle_timer(original_id, agent)

        # Register session atomically with a fully-built agent so no concurrent
        # caller ever sees agent=nil for this session. The duplicate-restore guard
        # is handled upstream by SessionRegistry#ensure via @restoring.
        @registry.create(session_id: original_id, updated_at: session_last_activity(session_data))
        @registry.with_session(original_id) do |s|
          s[:agent]      = agent
          s[:ui]         = ui
          s[:idle_timer] = idle_timer
        end

        original_id
      end

      # Last real activity recorded on disk, used as the registry's activity
      # clock when a session is restored for viewing. Legacy sessions without
      # updated_at fall back to created_at, then to now.
      private def session_last_activity(session_data)
        stamp = session_data[:updated_at] || session_data[:created_at]
        return Time.now if stamp.nil?

        stamp.is_a?(Time) ? stamp : Time.parse(stamp.to_s)
      rescue ArgumentError, TypeError
        Time.now
      end

      # Build an IdleCompressionTimer for a session.
      # Broadcasts session_update after successful compression so clients see the new cost.
      private def build_idle_timer(session_id, agent)
        Clacky::IdleCompressionTimer.new(
          agent:           agent,
          session_manager: @session_manager
        ) do |_success|
          broadcast_session_update(session_id)
        end
      end

      # Mask API key for display: show first 8 + last 4 chars, middle replaced with ****
      # Mask an api_key for safe display / transport to the browser.
      #
      # Contract: the returned string MUST contain "****" so callers (incl.
      # the frontend) can reliably detect "this is a display placeholder,
      # not a real key" and refuse to treat it as input. The old behaviour
      # of returning the raw value for short keys was a correctness bug —
      # it leaked short keys in plaintext to GET /api/config, and it let
      # short masked values slip past the frontend's mask-detection.
      def mask_api_key(key)
        return "" if key.nil? || key.empty?
        if key.length <= 12
          # Very short key — show the first char only, redact the rest.
          return "#{key[0]}****"
        end
        "#{key[0..7]}****#{key[-4..]}"
      end

      def json_response(res, status, data)
        res.status       = status
        res.content_type = "application/json; charset=utf-8"
        res["Access-Control-Allow-Origin"] = "*"
        res.body = JSON.generate(data)
      end

      # CORS preflight (OPTIONS) — respond with 204 + allow headers before any
      # auth/routing logic so cross-origin browsers can proceed with the real
      # request. Headers are echoed from the request where sensible.
      def handle_cors_preflight(req, res)
        res.status = 204
        res["Access-Control-Allow-Origin"]  = req["Origin"] || "*"
        res["Access-Control-Allow-Methods"] = "GET, POST, PUT, PATCH, DELETE, OPTIONS"
        res["Access-Control-Allow-Headers"] = req["Access-Control-Request-Headers"] ||
                                              "Content-Type, X-Lang, Authorization"
        res["Access-Control-Max-Age"]       = "86400"
        res.body = ""
      end

      def parse_json_body(req)
        return {} if req.body.nil? || req.body.empty?

        JSON.parse(req.body)
      rescue JSON::ParserError
        {}
      end

      # Parse a multipart/form-data request body to extract a single file upload.
      # Returns { filename:, data: } or nil when the field is not found.
      # This is a lightweight parser that handles the standard WEBrick multipart format.
      #
      # @param req [WEBrick::HTTPRequest]
      # @param field_name [String] The form field name to look for
      # @return [Hash, nil] { filename: String, data: String (binary) }
      private def parse_multipart_upload(req, field_name)
        content_type = req["Content-Type"].to_s
        return nil unless content_type.include?("multipart/form-data")

        # Extract boundary from Content-Type header
        boundary_match = content_type.match(/boundary=([^\s;]+)/)
        return nil unless boundary_match

        boundary = "--" + boundary_match[1].strip.gsub(/^"(.*)"$/, '')
        body     = req.body.to_s.b  # treat as binary

        # Split body by boundary and find the target field
        parts = body.split(Regexp.new(Regexp.escape(boundary)))
        parts.each do |part|
          # Each part has headers, then blank line, then body
          # Use \r\n\r\n or \n\n as separator between headers and body
          header_body_sep = part.index("\r\n\r\n") || part.index("\n\n")
          next unless header_body_sep

          sep_len     = part[header_body_sep, 4] == "\r\n\r\n" ? 4 : 2
          raw_headers = part[0, header_body_sep]
          raw_body    = part[(header_body_sep + sep_len)..]

          # Remove trailing CRLF from part body
          raw_body = raw_body.sub(/\r\n\z/, "").sub(/\n\z/, "")

          # Check Content-Disposition for our field name
          next unless raw_headers.include?("Content-Disposition")

          name_match = raw_headers.match(/name="([^"]+)"/)
          next unless name_match && name_match[1] == field_name

          file_match = raw_headers.match(/filename="([^"]*)"/)
          filename   = file_match ? file_match[1] : field_name

          return { filename: filename, data: raw_body }
        end

        nil
      end

      def not_found(res)
        res.status = 404
        res["Access-Control-Allow-Origin"] = "*"
        res.body   = "Not Found"
      end

      # ── Inner classes ─────────────────────────────────────────────────────────

      # Wraps a raw TCP socket, providing thread-safe WebSocket frame sending.
      #
      # IMPORTANT: send_raw is called from the Agent thread via broadcast() →
      # send_json(). A blocking socket write with no deadline can pin the Agent
      # thread indefinitely when the client's receive buffer fills up (silent
      # disconnects such as Wi-Fi handoff or NAT timeout, where TCP keepalive
      # defaults are measured in hours). Thread#raise on blocking native socket
      # writes is best-effort and unreliable, so instead we bound every write
      # with an explicit deadline using IO.select + write_nonblock and declare
      # the connection dead on timeout.
      class WebSocketConnection
        attr_accessor :session_id, :stream_assistant_text

        # Maximum time a single send_raw call is allowed to spend writing.
        # 5 seconds is generous for healthy LAN/Internet clients and short
        # enough that a stuck Agent becomes responsive again quickly.
        SEND_DEADLINE = 5.0

        # Warn threshold — any individual send_raw that exceeds this is logged
        # so we can spot sluggish clients before they fully hang.
        SEND_SLOW_WARN = 1.0

        def initialize(socket, version)
          @socket     = socket
          @version    = version
          @send_mutex = Mutex.new
          @closed     = false
          WebSocketConnection.apply_keepalive(socket)
        end

        # Returns true if the underlying socket has been detected as dead.
        def closed?
          @closed
        end

        # Force-close the connection (used by the interrupt watchdog when an
        # Agent thread is stuck on an unresponsive socket write).
        def force_close!
          @closed = true
          @socket.close
        rescue StandardError
          # best effort
        end

        # Send a JSON-serializable object over the WebSocket.
        # Returns true on success, false if the connection is dead.
        def send_json(data)
          send_raw(:text, JSON.generate(data))
        rescue => e
          Clacky::Logger.debug("WS send error (connection dead): #{e.message}")
          false
        end

        # Send a raw WebSocket frame.
        # Returns true on success, false on broken/closed/sluggish socket.
        #
        # Uses write_nonblock with an overall deadline so the caller (typically
        # the Agent thread) never blocks longer than SEND_DEADLINE, even if the
        # client silently stopped reading.
        def send_raw(type, data)
          started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

          @send_mutex.synchronize do
            return false if @closed

            outgoing = WebSocket::Frame::Outgoing::Server.new(
              version: @version,
              data: data,
              type: type
            )
            bytes = outgoing.to_s

            unless write_with_deadline(bytes, SEND_DEADLINE)
              # Deadline exceeded — treat as a dead connection so broadcast
              # purges it and the Agent thread is freed immediately.
              @closed = true
              begin
                @socket.close
              rescue StandardError
                # ignore
              end
              Clacky::Logger.warn(
                "[WS] send_raw deadline exceeded — closing sluggish connection " \
                "(bytes=#{bytes.bytesize}, deadline=#{SEND_DEADLINE}s)"
              )
              return false
            end
          end

          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
          if elapsed > SEND_SLOW_WARN
            Clacky::Logger.warn(
              "[WS] send_raw slow: #{elapsed.round(2)}s (type=#{type})"
            )
          end
          true
        rescue Errno::EPIPE, Errno::ECONNRESET, IOError, Errno::EBADF => e
          @closed = true
          Clacky::Logger.debug("WS send_raw error (client disconnected): #{e.message}")
          false
        rescue => e
          @closed = true
          Clacky::Logger.debug("WS send_raw unexpected error: #{e.message}")
          false
        end

        # Write `data` to the underlying socket, bounded by `deadline` seconds
        # of *total* wall time across partial writes. Returns true on full
        # success, false on timeout.
        private def write_with_deadline(data, deadline)
          remaining = data
          deadline_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) + deadline

          until remaining.empty?
            time_left = deadline_at - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            return false if time_left <= 0

            begin
              written = @socket.write_nonblock(remaining, exception: false)
            rescue Errno::EPIPE, Errno::ECONNRESET, IOError, Errno::EBADF
              raise
            end

            case written
            when :wait_writable
              ready = IO.select(nil, [@socket], nil, [time_left, 0.25].min)
              # Not ready → loop and re-check the overall deadline.
              next unless ready
            when Integer
              remaining = remaining.byteslice(written, remaining.bytesize - written)
            else
              # Nil or unexpected — treat as dead.
              return false
            end
          end

          true
        end

        # Enable TCP keepalive on the underlying socket so silently dead
        # peers are detected in minutes instead of the OS default of hours.
        # Best-effort: any failure is logged at debug level and ignored.
        def self.apply_keepalive(socket)
          return unless socket.respond_to?(:setsockopt)

          socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_KEEPALIVE, true)

          # TCP-level keepalive tuning — constants vary by platform and are
          # only set when available. Values chosen to detect dead peers in
          # roughly 60-90 seconds total.
          if defined?(Socket::IPPROTO_TCP)
            # Idle time before first probe (Linux: TCP_KEEPIDLE, macOS: TCP_KEEPALIVE)
            idle_const = if Socket.const_defined?(:TCP_KEEPIDLE)
                           Socket::TCP_KEEPIDLE
                         elsif Socket.const_defined?(:TCP_KEEPALIVE)
                           Socket::TCP_KEEPALIVE
                         end
            socket.setsockopt(Socket::IPPROTO_TCP, idle_const, 60) if idle_const

            if Socket.const_defined?(:TCP_KEEPINTVL)
              socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_KEEPINTVL, 10)
            end
            if Socket.const_defined?(:TCP_KEEPCNT)
              socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_KEEPCNT, 3)
            end
          end
        rescue StandardError => e
          Clacky::Logger.debug("[WS] failed to set keepalive: #{e.class}: #{e.message}")
        end
      end
    end
  end
end
