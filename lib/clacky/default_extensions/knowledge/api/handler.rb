# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "uri"
require_relative "../lib/knowledge"
require_relative "../lib/importer"

# Knowledge management API — backs the sidebar "Knowledge Base" page.
# Mounted at /api/ext/knowledge/. Entries are addressed by `path`, relative
# to entries/ (e.g. "青岚茶志/第一章/起源.md"); folders by their relative
# path ("" = top level). Folders are the user-facing structure (any depth).
class KnowledgeExt < Clacky::ApiExtension
  timeout 15

  # Past this size the model either truncates silently or costs a lot for one
  # click, so the panel refuses to tidy up and keeps the raw transcript.
  MAX_SUMMARY_CHARS = 20_000

  # GET /api/ext/knowledge/entries
  get "/entries" do
    store = Clacky::Knowledge.store
    store.ensure_dirs!
    entries = store.entries.map do |e|
      {
        path: store.relative(e.path), id: e.id, title: e.title,
        folder: e.folder, source: e.source, chars: e.body.strip.length,
        updated_at: File.mtime(e.path).utc.iso8601
      }
    end
    json(
      root: store.root,
      enabled: store.enabled?,
      switched_off: store.config["enabled"] == false,
      folders: store.folders,
      entries: entries
    )
  end

  # GET /api/ext/knowledge/entry?path=
  get "/entry" do
    entry = with_store { |s| s.load(path_param) }
    error!("not found", status: 404) unless entry
    json(entry: entry_json(entry))
  end

  # POST /api/ext/knowledge/entry  body: { path?, folder?, title, source?, body }
  # No path → create in `folder`; path → overwrite that entry in place.
  post "/entry" do
    b = json_body
    rel = with_store do |s|
      s.save(rel: b["path"], folder: b["folder"], title: b["title"], source: b["source"], body: b["body"])
    end
    json(ok: true, entry: entry_json(Clacky::Knowledge.store.load(rel)))
  end

  # POST /api/ext/knowledge/move  body: { path, folder }
  post "/move" do
    b = json_body
    rel = with_store { |s| s.move(b["path"], b["folder"]) }
    json(ok: true, path: rel)
  end

  # POST /api/ext/knowledge/folder  body: { parent?, name }
  post "/folder" do
    b = json_body
    rel = with_store { |s| s.create_folder(b["parent"], b["name"]) }
    json(ok: true, folder: rel)
  end

  # POST /api/ext/knowledge/folder/rename  body: { folder, name }
  post "/folder/rename" do
    b = json_body
    rel = with_store { |s| s.rename_folder(b["folder"], b["name"]) }
    json(ok: true, folder: rel)
  end

  # DELETE /api/ext/knowledge/folder?folder=   (whole folder → ~/.clacky/trash)
  delete "/folder" do
    with_store do |s|
      s.trash_folder(query_value("folder"), trash_dir: Clacky::TrashDirectory.new(s.root).trash_dir)
    end
    json(ok: true)
  end

  # DELETE /api/ext/knowledge/entry?path=   (moved to ~/.clacky/trash)
  delete "/entry" do
    with_store do |s|
      s.trash(path_param, trash_dir: Clacky::TrashDirectory.new(s.root).trash_dir)
    end
    json(ok: true)
  end

  # POST /api/ext/knowledge/preview   multipart: file
  # Converts one uploaded file to entry fields WITHOUT saving (PDF / Word are
  # parsed to text). The panel shows it for review, then saves via POST /entry.
  post "/preview", timeout: 120 do
    fields = with_upload { |importer, path, filename| importer.read_file(path, filename: filename) }
    json(ok: true, **fields)
  end

  # POST /api/ext/knowledge/upload   multipart: file, folder?
  # Saves one file straight away — used by folder import, where the browser
  # reads the folder on the user's machine and sends supported files one by
  # one, each with the folder it should land in (sub-folders are kept).
  post "/upload", timeout: 120 do
    folder = form_text("folder")
    rel = with_upload { |importer, path, filename| importer.import_file(path, filename: filename, folder: folder) }
    json(ok: true, path: rel)
  end

  # GET /api/ext/knowledge/stats?range=week&session=&theme=
  # Aggregated on the fly from the monthly question log: the range only picks
  # which month files are read, so a year of history never blocks the panel.
  get "/stats" do
    json(Clacky::Knowledge.stats.report(
      days: query_value("range").to_s,
      session: query_value("session"),
      theme: query_value("theme")
    ))
  end

  # GET /api/ext/knowledge/settings
  # `allow_all_tools` mirrors the owner switch: on (the default) leaves the
  # Knowledge Base agent with every tool, memory and skills; off pins it to
  # kb_search / kb_read. Rendered as the positive switch so "on" reads as the
  # normal state; the whitelist itself is still stored as a `tools_allow` entry.
  get "/settings" do
    json(allow_all_tools: !Clacky::AgentProfile.load("knowledge").tools_restricted?)
  end

  # POST /api/ext/knowledge/settings  body: { allow_all_tools: true | false }
  # Stored as owner data outside the package
  # (~/.clacky/ext-data/knowledge/agent_settings.yml), so an upgrade keeps it.
  # New sessions pick it up; running ones keep the profile they started with.
  post "/settings" do
    allow_all = json_body["allow_all_tools"]
    error!("allow_all_tools must be true or false", status: 422) unless [true, false].include?(allow_all)

    Clacky::ExtensionLoader.save_agent_settings(
      "knowledge",
      allow_all ? {} : { "agents" => { "knowledge" => { "tools_allow" => %w[kb_search kb_read] } } }
    )
    json(allow_all_tools: allow_all)
  end

  # GET /api/ext/knowledge/cases   recall-test question list
  get "/cases" do
    json(cases: Clacky::Knowledge.store.recall_cases)
  end

  # POST /api/ext/knowledge/cases  body: { cases: ["…"] }
  # Whole-list replace: the panel keeps the order it shows.
  post "/cases" do
    list = json_body["cases"]
    error!("cases must be an array", status: 422) unless list.is_a?(Array)
    json(cases: Clacky::Knowledge.store.save_recall_cases(list))
  end

  # POST /api/ext/knowledge/transcribe  body: { audio_base64, mime_type? }
  # One voice segment → text, for the "record audio" importer. Same STT path
  # (and billing) as the meeting panel; nothing is stored here.
  post "/transcribe", timeout: 120 do
    b = json_body
    audio = b["audio_base64"].to_s
    error!("audio_base64 required", status: 422) if audio.empty?
    mime = b["mime_type"].to_s.split(";").first.to_s.strip
    mime = "audio/webm" if mime.empty?

    result = call_stt(audio, mime)
    unless result["success"]
      # Missing STT is a settings gap, not a service failure — the panel turns
      # this type into a message that points at the media settings row.
      if result["error_type"] == "not_configured"
        error!("No speech-to-text model is configured.", status: 422, error_type: "stt_not_configured")
      else
        error!(result["error"] || "STT failed", status: 502)
      end
    end
    record_stt_usage(result)
    json(text: result["text"].to_s.strip)
  end

  # POST /api/ext/knowledge/summarize  body: { text, lang? }
  # Rewrites a raw transcript into written prose with the user's chat model —
  # spoken notes ramble too much to file as they are. The panel keeps the raw
  # text, so a failure here never loses anything.
  post "/summarize", timeout: 180 do
    b = json_body
    text = b["text"].to_s.strip
    error!("text required", status: 422) if text.empty?
    error!("text too long (max #{MAX_SUMMARY_CHARS} characters)", status: 422) if text.length > MAX_SUMMARY_CHARS

    result = call_llm(summary_prompt(text, b["lang"]))
    unless result["success"]
      if result["error_type"] == "not_configured"
        error!("No chat model is configured.", status: 422, error_type: "llm_not_configured")
      else
        error!(result["error"] || "Summarize failed", status: 502)
      end
    end
    json(text: result["text"])
  end

  # POST /api/ext/knowledge/search  body: { query, limit? }
  # Same BM25 index the agent uses — shows what a question would retrieve.
  post "/search" do
    q = json_body["query"].to_s.strip
    error!("query required", status: 422) if q.empty?
    limit = json_body["limit"].to_i
    limit = Clacky::Knowledge.top_k if limit <= 0
    store = Clacky::Knowledge.store
    hits = Clacky::Knowledge.index.search(q, limit: [limit, 20].min)
    json(
      top_k: Clacky::Knowledge.top_k,
      hits: hits.map do |h|
        { path: store.relative(h.entry.path), title: h.entry.title, folder: h.entry.folder,
          source: h.entry.source, score: h.score.round(3), text: Clacky::Knowledge.snippet(h.text) }
      end
    )
  end

  # WEBrick only parses the query string into req.query for GET/HEAD, so a
  # DELETE ?path= arrives empty there; fall back to the raw query string.
  private def path_param
    query_value("path")
  end

  private def query_value(name)
    query[name] || URI.decode_www_form(req.query_string.to_s).to_h[name]
  end

  private def with_store
    yield Clacky::Knowledge.store
  rescue Clacky::Knowledge::Store::PathError => e
    error!(e.message, status: 422)
  end

  # Write the multipart "file" field to a temp path and yield
  # (importer, path, filename); the temp file is gone afterwards.
  private def with_upload
    upload = req.query["file"]
    error!("missing file", status: 422) unless upload
    filename = upload.respond_to?(:filename) && upload.filename ? upload.filename.to_s : "upload.txt"
    filename = File.basename(filename.dup.force_encoding("UTF-8").scrub(""))
    data = upload.to_s
    store = Clacky::Knowledge.store
    store.ensure_dirs!
    importer = Clacky::Knowledge::Importer.new(store)
    Dir.mktmpdir("clacky-kb-upload") do |dir|
      path = File.join(dir, "upload#{File.extname(filename).downcase}")
      File.binwrite(path, data)
      yield importer, path, filename
    end
  rescue Clacky::Knowledge::Importer::UnsupportedError => e
    error!(e.message, status: 415)
  rescue Clacky::Knowledge::Importer::ImportError, Clacky::Knowledge::Store::PathError => e
    error!(e.message, status: 422)
  end

  # Plain-text multipart field (UTF-8), blank → nil.
  private def form_text(name)
    v = req.query[name].to_s.dup.force_encoding("UTF-8").scrub("").strip
    v.empty? ? nil : v
  end

  private def entry_json(entry)
    store = Clacky::Knowledge.store
    {
      path: store.relative(entry.path), id: entry.id, title: entry.title,
      folder: entry.folder, source: entry.source, body: entry.body.strip,
      updated_at: File.mtime(entry.path).utc.iso8601
    }
  end

  # ── Voice import: STT + rewrite ────────────────────────────────────────────

  private def call_stt(audio_base64, mime_type)
    Clacky::Media::Generator.new(agent_config).generate_transcription(
      audio_base64: audio_base64,
      mime_type: mime_type
    )
  rescue StandardError => e
    logger.error("STT call failed: #{e.message}")
    { "success" => false, "text" => nil, "error" => e.message }
  end

  # Every transcribed segment costs money upstream, including the ones the
  # user later edits away, so the ledger row is written per segment.
  private def record_stt_usage(result)
    require_relative "../../../billing/media_usage"
    Clacky::Billing::MediaUsage.record(result, kind: "stt")
  rescue StandardError => e
    logger.warn("STT billing record failed: #{e.message}")
  end

  # One-off chat completion on the user's current model — the same card the
  # agent uses, so there is nothing extra to configure.
  private def call_llm(prompt)
    config = agent_config
    return { "success" => false, "error_type" => "not_configured" } unless config

    opts = config.client_options
    api_key = opts.delete(:api_key).to_s
    return { "success" => false, "error_type" => "not_configured" } if api_key.empty?

    require_relative "../../../client"
    client = Clacky::Client.new(api_key, **opts)
    text = client.send_message(prompt, model: config.model_name, max_tokens: 4000).to_s.strip
    return { "success" => false, "error" => "empty response" } if text.empty?

    { "success" => true, "text" => text }
  rescue StandardError => e
    logger.error("LLM call failed: #{e.message}")
    { "success" => false, "error" => e.message }
  end

  private def summary_prompt(text, lang)
    if lang.to_s.start_with?("en")
      <<~PROMPT
        The text below is a speech-to-text transcript of someone talking. Rewrite it as clean written prose for a knowledge base:
        - Remove filler words ("um", "you know"), stutters, false starts and repetitions.
        - Keep every fact, number, name and conclusion. Never add anything the transcript does not say.
        - Split it into natural paragraphs; use short Markdown headings when several topics are covered.
        - Output only the rewritten text. No preface, no explanation, no quotes around it.

        Transcript:
        #{text}
      PROMPT
    else
      <<~PROMPT
        下面是一段口头讲话的语音转写。请把它整理成通顺的书面文字，用于存入知识库：
        - 删掉「嗯、那个、就是说」这类口头语，以及结巴、重复、说到一半改口的部分。
        - 保留全部事实、数字、名称和结论，不要添加转写里没有的内容，不要编造。
        - 按内容分成自然段落；涉及多个话题时可以用简短的小标题（Markdown）。
        - 只输出整理后的正文，不要写前言、说明或引号。

        转写原文：
        #{text}
      PROMPT
    end
  end
end
