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

  # AI paragraph recovery works on ~3 500-character pieces: small enough that
  # the model never truncates, large enough that a whole chapter is a handful
  # of calls. 80 000 characters is twenty pieces — beyond that the cost of one
  # click stops being reasonable.
  MAX_FORMAT_CHARS = 80_000
  FORMAT_PIECE = 3_500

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
      folder_order: store.folder_order,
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

  # POST /api/ext/knowledge/order  body: { parent, order: [name, …] }
  # Dragging folders in the panel sends the whole level it just showed, so the
  # write is a plain replace and never depends on the previous file contents.
  post "/order" do
    b = json_body
    list = b["order"]
    error!("order must be an array", status: 422) unless list.is_a?(Array)
    with_store { |s| s.save_folder_order(b["parent"].to_s, list) }
    json(ok: true)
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
  # the kb tools. Rendered as the positive switch so "on" reads as the normal
  # state; the whitelist itself is still stored as a `tools_allow` entry.
  # `follow_up_questions` is off by default and asks the advisor extension to
  # suggest follow-up questions after each answer. `follow_up_available` is
  # false while that extension is disabled — the switch has no effect then.
  get "/settings" do
    json(
      allow_all_tools: !Clacky::AgentProfile.load("knowledge").tools_restricted?,
      follow_up_questions: Clacky::Knowledge.follow_up_questions?,
      follow_up_available: Clacky::Knowledge.follow_up_available?
    )
  end

  # POST /api/ext/knowledge/settings
  # body: { allow_all_tools: true | false, follow_up_questions?: true | false }
  # Stored as owner data outside the package
  # (~/.clacky/ext-data/knowledge/agent_settings.yml), so an upgrade keeps it.
  # New sessions pick it up; running ones keep the profile they started with.
  post "/settings" do
    body = json_body
    allow_all = body["allow_all_tools"]
    error!("allow_all_tools must be true or false", status: 422) unless [true, false].include?(allow_all)

    follow_up = if body.key?("follow_up_questions")
      body["follow_up_questions"]
    else
      Clacky::Knowledge.follow_up_questions?
    end
    error!("follow_up_questions must be true or false", status: 422) unless [true, false].include?(follow_up)

    Clacky::Knowledge.save_settings(allow_all: allow_all, follow_up_questions: follow_up)
    json(
      allow_all_tools: allow_all,
      follow_up_questions: follow_up,
      follow_up_available: Clacky::Knowledge.follow_up_available?
    )
  end

  # GET /api/ext/knowledge/cases   recall-test question list
  get "/cases" do
    json(cases: Clacky::Knowledge.store.recall_cases)
  end

  # POST /api/ext/knowledge/cases  body: { cases: ["…" | { q:, expect:, must:, forbid:, type: }] }
  # Whole-list replace: the panel keeps the order it shows.
  post "/cases" do
    list = json_body["cases"]
    error!("cases must be an array", status: 422) unless list.is_a?(Array)
    cleaned = begin
      Clacky::Knowledge.store.save_recall_cases(list)
    rescue ArgumentError => e
      error!(e.message, status: 422)
    end
    json(cases: cleaned)
  end

  # POST /api/ext/knowledge/cases/run  body: { indexes?: [0, 3, …] }
  # Grades the saved questions against the BM25 retriever: a case passes when
  # every expected entry lands in the top-k that would be injected. Pure local
  # work, no model call, so the whole list runs in milliseconds.
  post "/cases/run", timeout: 60 do
    store = Clacky::Knowledge.store
    cases = store.recall_cases
    config = store.config
    top_k = Clacky::Knowledge.top_k(config)
    per_entry = Clacky::Knowledge.per_entry(config)
    ratio = Clacky::Knowledge.ratio(config)
    index = Clacky::Knowledge.index

    results = picked_indexes(json_body["indexes"], cases.size).map do |i|
      item = cases[i]
      expect = Array(item["expect"])
      hits = index.search(item["q"].to_s, limit: top_k, per_entry: per_entry, ratio: ratio)
      matched = expect.select { |want| hits.any? { |hit| entry_matches?(want, hit, store) } }
      status = if expect.empty? then "unchecked"
               elsif matched.size == expect.size then "pass"
               else "miss"
               end
      {
        index: i,
        q: item["q"].to_s,
        type: item["type"],
        status: status,
        expect: expect,
        matched: matched,
        missing: expect - matched,
        hits: hits.map do |hit|
          { path: store.relative(hit.entry.path), title: hit.entry.title, score: hit.score.round(3) }
        end
      }
    end

    # Two tiers, each summing to its own base: recall (recalled + no_hits =
    # total) and grading (passed + missed + unchecked = recalled). Counting the
    # grading statuses over every question double-counted the ones that found
    # nothing and left the four numbers unable to add up.
    recalled = results.select { |r| r[:hits].any? }

    json(
      run_at: Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
      top_k: top_k,
      total: results.size,
      recalled: recalled.size,
      no_hits: results.size - recalled.size,
      passed: recalled.count { |r| r[:status] == "pass" },
      missed: recalled.count { |r| r[:status] == "miss" },
      unchecked: recalled.count { |r| r[:status] == "unchecked" },
      results: results
    )
  end

  # POST /api/ext/knowledge/cases/grade  body: { indexes?: [0, 3, …] }
  # Recall only proves the right document came back; a grounded model can still
  # answer «中央参议员» when the entry says otherwise. This asks the question
  # with the same passages the agent would have been given, then hands the
  # reply to a fresh model call that judges it against must (facts it has to
  # state) and forbid (facts it must not state). The judge sees only the
  # question, the reply and the rules — no passages — so a phrase mentioned
  # only to deny it is not mistaken for one stated as fact. Two calls per
  # question, so the panel sends batches.
  post "/cases/grade", timeout: 120 do
    store = Clacky::Knowledge.store
    cases = store.recall_cases
    config = store.config
    index = Clacky::Knowledge.index
    top_k = Clacky::Knowledge.top_k(config)
    per_entry = Clacky::Knowledge.per_entry(config)
    ratio = Clacky::Knowledge.ratio(config)

    results = picked_indexes(json_body["indexes"], cases.size).map do |i|
      item = cases[i]
      q = item["q"].to_s
      must = Array(item["must"]).map { |t| t.to_s.strip }.reject(&:empty?)
      forbid = Array(item["forbid"]).map { |t| t.to_s.strip }.reject(&:empty?)

      # No rule to check against means this question can only be recall-tested;
      # saying so is better than calling it correct.
      if must.empty? && forbid.empty?
        next { index: i, q: q, verdict: "unchecked", missing: [], violated: [] }
      end

      hits = index.search(q, limit: top_k, per_entry: per_entry, ratio: ratio)
      result = call_llm(grading_prompt(hits, q), max_tokens: 2500)
      unless result["success"]
        if result["error_type"] == "not_configured"
          error!("No chat model is configured.", status: 422, error_type: "llm_not_configured")
        end
        next { index: i, q: q, verdict: "error", missing: [], violated: [], error: result["error"] }
      end

      answer = result["text"].to_s
      verdict = call_llm(verdict_prompt(q, answer, must, forbid), max_tokens: 1000)
      unless verdict["success"]
        if verdict["error_type"] == "not_configured"
          error!("No chat model is configured.", status: 422, error_type: "llm_not_configured")
        end
        next { index: i, q: q, verdict: "error", missing: [], violated: [], error: verdict["error"] }
      end

      missing, violated = parse_verdict(verdict["text"].to_s, must, forbid)
      if missing.nil?
        next { index: i, q: q, verdict: "error", missing: [], violated: [],
               error: "unreadable verdict" }
      end

      {
        index: i, q: q, answer: answer,
        verdict: missing.empty? && violated.empty? ? "correct" : "wrong",
        missing: missing, violated: violated
      }
    end

    answered = results.reject { |r| r[:verdict] == "unchecked" || r[:verdict] == "error" }
    json(
      checked_at: Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
      total: results.size,
      correct: answered.count { |r| r[:verdict] == "correct" },
      wrong: answered.count { |r| r[:verdict] == "wrong" },
      unchecked: results.count { |r| r[:verdict] == "unchecked" },
      failed: results.count { |r| r[:verdict] == "error" },
      results: results
    )
  end

  # The agent-facing reminder tells the model it may call kb_search / kb_read.
  # This call runs single-shot with no tools behind it, so that invitation makes
  # the model reply with a tool call instead of an answer — the prompt has to
  # rule it out and ask for prose.
  private def grading_prompt(hits, question)
    <<~MD.strip
      <knowledge_base>
      Passages retrieved from the user's knowledge base (may be partial or irrelevant).
      Answer the question in Chinese using only these passages. Do not call tools and do
      not output tool calls. If the passages do not contain the answer, say so plainly.

      #{Clacky::Knowledge.format_hits(hits, question)}
      </knowledge_base>

      #{question}
    MD
  end

  # A run may cover the whole set or just the rows the panel sent; unknown,
  # duplicate and out-of-range indexes are dropped rather than raising.
  private def picked_indexes(wanted, size)
    return (0...size).to_a unless wanted.is_a?(Array)

    wanted.map { |i| i.to_i }.select { |i| i >= 0 && i < size }.uniq
  end

  # Judging is a separate, context-free call: the judge sees only the question,
  # the reply and the rules — never the passages the reply was built from — so
  # it has to read what the reply actually says, and a phrase mentioned only to
  # deny it is not taken for one stated as fact.
  private def verdict_prompt(question, answer, must, forbid)
    bullets = lambda { |list| list.empty? ? "(none)" : list.map { |t| "- #{t}" }.join("\n") }
    <<~MD.strip
      Below is a question, the answer a model gave to it, and the rules for
      grading that answer.

      Question:
      #{question}

      Answer:
      #{answer}

      must (facts the answer has to state):
      #{bullets.call(must)}

      forbid (phrases the answer must not state as fact):
      #{bullets.call(forbid)}

      Judge only the answer itself:
      - missing: entries of must the answer does not actually state. Denying,
        doubting or quoting the rule itself does not count as stating it.
      - violated: entries of forbid the answer states as fact. Mentioning one
        only to deny it — "no X", "not X", "X has not been found" — does not
        count as stating it.

      Reply with JSON only, no prose and no code fence:
      {"missing": ["..."], "violated": ["..."]}
      Copy each entry exactly as written above; use an empty array when none apply.
    MD
  end

  # The model returns the two lists as JSON, possibly wrapped in a code fence.
  # Anything that fails to parse is an error rather than a guess, and only
  # terms the question itself declared may come back: the model cannot invent
  # a phrase and have it reported. nil means unreadable.
  private def parse_verdict(text, must, forbid)
    body = text.to_s.strip.sub(/\A```(?:json)?\s*/i, "").sub(/\s*```\z/, "")
    start = body.index("{")
    finish = body.rindex("}")
    return nil unless start && finish && finish > start

    data = JSON.parse(body[start..finish])
    return nil unless data.is_a?(Hash)

    missing = must & Array(data["missing"]).map { |t| t.to_s.strip }
    violated = forbid & Array(data["violated"]).map { |t| t.to_s.strip }
    [missing, violated]
  rescue JSON::ParserError
    nil
  end

  # An expected entry may be written as a path, a path without ".md", an id or
  # a title — the panel offers paths, but a hand-written set usually uses
  # titles, and rejecting those would look like a retrieval failure.
  private def entry_matches?(want, hit, store)
    needle = want.to_s.strip.sub(/\.md\z/i, "")
    return false if needle.empty?

    rel = store.relative(hit.entry.path)
    [rel, rel.sub(/\.md\z/i, ""), hit.entry.id.to_s, hit.entry.title.to_s].include?(needle)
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

  # POST /api/ext/knowledge/format  body: { text, lang? }
  # Paragraph recovery for extracted documents. The rules in Normalizer fix the
  # common case; this endpoint is the fallback for text a rule cannot read — a
  # page of OCR where the paragraph breaks are semantic rather than punctuated.
  # The model is only allowed to move whitespace, and every piece it returns is
  # compared with its input before use: a single changed character sends that
  # piece back to the rule-based result. Nothing it writes can reach an entry
  # unverified.
  post "/format", timeout: 600 do
    b = json_body
    text = b["text"].to_s
    error!("text required", status: 422) if text.strip.empty?
    error!("text too long (max #{MAX_FORMAT_CHARS} characters)", status: 422) if text.length > MAX_FORMAT_CHARS
    error!("No chat model is configured.", status: 422, error_type: "llm_not_configured") unless agent_config

    pieces = format_pieces(text)
    rewritten = 0
    rejected = 0
    failed = 0
    out = pieces.map do |piece|
      tidied = tidy_piece(piece, b["lang"])
      if tidied == :failed
        failed += 1
        Clacky::Knowledge::Normalizer.reflow(piece)
      elsif tidied.nil?
        rejected += 1
        Clacky::Knowledge::Normalizer.reflow(piece)
      else
        rewritten += 1 if tidied != piece
        tidied
      end
    end

    json(text: out.join("\n\n"), rewritten: rewritten, rejected: rejected,
         failed: failed, pieces: pieces.size)
  end

  # POST /api/ext/knowledge/search  body: { query, limit?, mode? }
  # Default is the same BM25 the agent uses — the recall test shows what a
  # question would retrieve. The panel's full-text filter sends mode: "phrase"
  # so only chunks holding the query verbatim match.
  #
  # Each hit carries two views of the same chunk: `excerpt` is the short window
  # a result row shows, `snippet` is the whole matched passage the row expands
  # into. Sending both keeps expanding a row from fetching the entry — and a
  # card can never end up showing the entire document instead of its passage.
  post "/search" do
    q = json_body["query"].to_s.strip
    error!("query required", status: 422) if q.empty?
    limit = json_body["limit"].to_i
    limit = Clacky::Knowledge.top_k if limit <= 0
    store = Clacky::Knowledge.store
    phrase = json_body["mode"].to_s == "phrase"
    hits = if phrase
             Clacky::Knowledge.index.search_phrase(q, limit: [limit, 50].min)
           else
             Clacky::Knowledge.search(q, limit: [limit, 20].min)
           end
    terms = phrase ? Clacky::Knowledge::Index.query_terms(q) : Clacky::Knowledge::Index.tokenize(q).uniq
    json(
      top_k: Clacky::Knowledge.top_k,
      terms: terms,
      hits: hits.map do |h|
        { path: store.relative(h.entry.path), title: h.entry.title, folder: h.entry.folder,
          source: h.entry.source, chars: h.entry.body.strip.length,
          updated_at: File.mtime(h.entry.path).utc.iso8601,
          score: h.score.round(3), excerpt: Clacky::Knowledge.excerpt(h.text, terms),
          snippet: Clacky::Knowledge.snippet(h.text, q) }
      end
    )
  end

  private def path_param
    query_value("path")
  end

  # WEBrick's req.query is GET/HEAD-only and hands back percent-decoded values
  # tagged ASCII-8BIT — a Chinese topic would never equal the UTF-8 folder name
  # it names. Decode the raw query string instead, as the host's handlers do.
  private def query_value(name)
    URI.decode_www_form(req.query_string.to_s).to_h[name]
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
  private def call_llm(prompt, max_tokens: 4000)
    config = agent_config
    return { "success" => false, "error_type" => "not_configured" } unless config

    opts = config.client_options.dup
    api_key = opts.delete(:api_key).to_s
    return { "success" => false, "error_type" => "not_configured" } if api_key.empty?

    require_relative "../../../client"
    # This one-shot call never retries, so it opts out of the agent loop's
    # "retrying..." error copy; the panel would otherwise promise a retry.
    client = Clacky::Client.new(api_key, **opts.merge(retry_hint: false))
    text = client.send_message(prompt, model: config.model_name, max_tokens: max_tokens).to_s.strip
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

  # ── Paragraph recovery ─────────────────────────────────────────────────────

  # One piece at a time, cut on paragraph boundaries so the model always sees
  # whole sentences. A single paragraph longer than a piece (a 40 000-char line
  # straight out of a PDF) is rule-reflowed first — past that length the model
  # would start summarising instead of re-wrapping.
  private def format_pieces(text)
    pieces = []
    buf = +""
    text.split(/\n\s*\n/).each do |para|
      para = Clacky::Knowledge::Normalizer.reflow(para) if para.length > FORMAT_PIECE
      if !buf.empty? && buf.length + para.length > FORMAT_PIECE
        pieces << buf
        buf = +""
      end
      buf = buf.empty? ? para.dup : "#{buf}\n\n#{para}"
    end
    pieces << buf unless buf.strip.empty?
    pieces
  end

  # The model's text when it reproduced the input character for character apart
  # from whitespace, nil when it changed the wording, and :failed when the call
  # itself did not produce anything — the panel tells the user apart.
  private def tidy_piece(piece, lang)
    result = call_llm(format_prompt(piece, lang), max_tokens: format_token_budget)
    return :failed unless result["success"]

    text = result["text"].to_s.strip
    return :failed if text.empty?
    return nil unless Clacky::Knowledge::Normalizer.same_text?(piece, text)

    text
  end

  # Reasoning models spend an unpredictable share of the budget before the first
  # output token: a 4 000-token cap came back empty on a 1 200-character page.
  private def format_token_budget
    ceiling = Clacky::Providers.max_output_for(agent_config && agent_config.model_name) || 16_384
    [ceiling, 16_384].min
  end

  private def format_prompt(text, lang)
    if lang.to_s.start_with?("en")
      <<~PROMPT
        The text below was extracted from a PDF or Word file, so its paragraph breaks were lost. Restore the layout:
        - Put a blank line between paragraphs. Join lines that were split in the middle of a sentence.
        - Do not rewrite, reword, shorten, extend or reorder anything. Every character and every punctuation mark must stay exactly as it is.
        - Do not add headings, numbering, Markdown markers or any explanation.
        - Output only the text itself.

        Text:
        #{text}
      PROMPT
    else
      <<~PROMPT
        下面这段文字是从 PDF / Word 里提取出来的，段落的换行已经丢失。请只做排版恢复：
        - 在段落之间插入空行；一句话被硬换行截断的，接回同一行。
        - 不要改写、润色、删减、补充或调整任何文字，一个字都不要变，标点也不要改。
        - 不要添加标题、编号、Markdown 标记，也不要写任何说明文字。
        - 直接输出整理后的文字本身。

        原文：
        #{text}
      PROMPT
    end
  end
end
