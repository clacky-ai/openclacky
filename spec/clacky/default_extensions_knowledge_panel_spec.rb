# frozen_string_literal: true

require "spec_helper"
require "open3"

KB_PANEL_EXT_DIR = File.expand_path("../../lib/clacky/default_extensions/knowledge", __dir__)
require File.join(KB_PANEL_EXT_DIR, "lib/knowledge")

RSpec.describe "Knowledge management (store writes + API)" do
  let(:root) { Dir.mktmpdir }
  let(:trash) { Dir.mktmpdir }
  let(:store) { Clacky::Knowledge.store }

  before { Clacky::Knowledge.root = root }
  after do
    Clacky::Knowledge.root = nil
    [root, trash].each { |d| FileUtils.remove_entry(d) if Dir.exist?(d) }
  end

  describe "Store#resolve" do
    it "accepts .md paths inside entries/ only" do
      expect(store.resolve("产品/青岚茶.md")).to eq(File.join(File.expand_path(root), "entries", "产品", "青岚茶.md"))
      ["../kb.yml", "../../etc/passwd.md", "/tmp/x.md", "a.txt", "", "entries/../../x.md"].each do |bad|
        expect { store.resolve(bad) }.to raise_error(Clacky::Knowledge::Store::PathError), bad
      end
    end
  end

  describe "Store#save" do
    it "creates entries/<folder>/<title>.md with frontmatter and de-duplicates names" do
      rel = store.save(folder: "青岚茶志/第一章", title: "起源", source: "手册 p.3", body: "清明前后采摘。\n")
      expect(rel).to eq("青岚茶志/第一章/起源.md")
      entry = store.load(rel)
      expect(entry.to_h).to include(title: "起源", folder: "青岚茶志/第一章", source: "手册 p.3")
      expect(entry.body.strip).to eq("清明前后采摘。")
      expect(File.read(store.resolve(rel))).to start_with("---\n")

      expect(store.save(folder: "青岚茶志/第一章", title: "起源", body: "x")).to eq("青岚茶志/第一章/起源-2.md")
      expect(store.save(title: "a/b:c", body: "x")).to eq("a-b-c.md")
      expect(store.save(folder: "../x/ .. /y:z", title: "t", body: "x")).to eq("x/y-z/t.md")
      expect(store.load("a-b-c.md").folder).to eq("")
    end

    it "updates in place, keeping hand-written frontmatter keys and dropping cleared / legacy ones" do
      FileUtils.mkdir_p(File.join(root, "entries"))
      File.write(File.join(root, "entries", "doc.md"), "---\nid: my-id\ntitle: Old\ncategory: C\nsource: S\n---\nold\n")
      store.save(rel: "doc.md", title: "New", source: "", body: "new")
      entry = store.load("doc.md")
      expect(entry.id).to eq("my-id")
      expect(entry.to_h).to include(title: "New", source: nil)
      expect(entry.body.strip).to eq("new")
      expect(File.read(store.resolve("doc.md"))).not_to include("category")
    end

    it "requires a title" do
      expect { store.save(title: "  ", body: "x") }.to raise_error(Clacky::Knowledge::Store::PathError)
    end

    it "is picked up by the search index right away" do
      store.save(folder: "产品", title: "青岚茶", body: "冲泡水温 95 度。")
      expect(Clacky::Knowledge.index.search("水温").map { |h| h.entry.title }).to eq(["青岚茶"])
    end
  end

  describe "Store#trash" do
    it "moves the file to the trash with a metadata sidecar and keeps its (now empty) folder" do
      rel = store.save(folder: "c", title: "t", body: "x")
      dest = store.trash(rel, trash_dir: trash)
      expect(File.exist?(store.resolve(rel))).to be false
      expect(store.folders).to eq(["c"])
      meta = JSON.parse(File.read("#{dest}.metadata.json"))
      expect(meta).to include("original_path" => store.resolve(rel), "deleted_by" => "knowledge_panel")
    end
  end

  describe "folders" do
    it "lists every folder (empty ones too), creates, renames, and rejects escapes" do
      store.save(folder: "书/第一章", title: "a", body: "x")
      expect(store.create_folder("书", "第二章")).to eq("书/第二章")
      expect(store.folders).to eq(%w[书 书/第一章 书/第二章])
      expect { store.create_folder("书", "第二章") }.to raise_error(Clacky::Knowledge::Store::PathError, "already exists")
      expect { store.create_folder("", "  ") }.to raise_error(Clacky::Knowledge::Store::PathError)
      expect { store.create_folder("../..", "x") }.to raise_error(Clacky::Knowledge::Store::PathError)

      expect(store.rename_folder("书", "青岚茶志")).to eq("青岚茶志")
      expect(store.entries.map(&:folder)).to eq(["青岚茶志/第一章"])
      expect { store.rename_folder("", "x") }.to raise_error(Clacky::Knowledge::Store::PathError)
      expect { store.rename_folder("nope", "x") }.to raise_error(Clacky::Knowledge::Store::PathError, "not found")
    end

    it "moves an entry between folders, de-duplicating the name" do
      a = store.save(folder: "书/第一章", title: "起源", body: "1")
      store.save(title: "起源", body: "2")
      expect(store.move(a, "")).to eq("起源-2.md")
      expect(store.move("起源.md", "书/第一章")).to eq("书/第一章/起源.md")
      expect(store.move("书/第一章/起源.md", "书/第一章")).to eq("书/第一章/起源.md")
      expect(store.entries.map { |e| store.relative(e.path) }).to contain_exactly("起源-2.md", "书/第一章/起源.md")
      expect(store.folders).to eq(%w[书 书/第一章])
    end

    it "trashes a whole folder" do
      store.save(folder: "书/第一章", title: "a", body: "x")
      dest = store.trash_folder("书", trash_dir: trash)
      expect(store.entries).to be_empty
      expect(store.folders).to be_empty
      expect(File.exist?(File.join(dest, "第一章", "a.md"))).to be true
      expect(JSON.parse(File.read("#{dest}.metadata.json"))).to include("file_type" => "directory")
      expect { store.trash_folder("", trash_dir: trash) }.to raise_error(Clacky::Knowledge::Store::PathError)
    end
  end

  describe "recall test cases" do
    it "starts empty and keeps the list beside kb.yml, outside entries/" do
      expect(store.recall_cases).to eq([])

      expect(store.save_recall_cases([" 开放时间？ ", "", "开放时间？", "门票多少"]))
        .to eq(["开放时间？", "门票多少"])
      expect(store.cases_path).to eq(File.join(File.expand_path(root), "recall_cases.json"))
      expect(store.entries).to be_empty
      expect(store.folders).to be_empty
      expect(store.recall_cases).to eq(["开放时间？", "门票多少"])
    end

    it "ignores a corrupt or unexpected file instead of raising" do
      FileUtils.mkdir_p(root)
      File.write(store.cases_path, "{not json")
      expect(store.recall_cases).to eq([])

      File.write(store.cases_path, JSON.generate("cases" => ["a", 2, nil]))
      expect(store.recall_cases).to eq(%w[a 2])
    end

    it "caps the number of questions and each question's length" do
      max = Clacky::Knowledge::Store::MAX_CASES
      expect(store.save_recall_cases((1..(max + 5)).map { |i| "q#{i}" }).size).to eq(max)

      chars = Clacky::Knowledge::Store::MAX_CASE_CHARS
      expect(store.save_recall_cases(["字" * (chars + 50)]).first.length).to eq(chars)
    end
  end

  describe "API handler" do
    let(:handler_class) do
      Clacky::ApiExtension.reset_registry!
      load(File.join(KB_PANEL_EXT_DIR, "api/handler.rb"), true)
      Clacky::ApiExtension.pending_subclasses.last
    end

    after { Clacky::ApiExtension.reset_registry! }

    def call(method, pattern, body: nil, query: {}, query_string: nil, http_server: nil)
      route = handler_class.routes.find { |r| r.method == method && r.pattern == pattern }
      req = double("request", body: body && JSON.generate(body), query: query, query_string: query_string)
      handler_class.new(req: req, res: nil, route: route, params: {}, http_server: http_server).invoke
      raise "handler did not respond"
    rescue Clacky::ApiExtension::Halt => halt
      [halt.status, JSON.parse(halt.payload)]
    end

    describe "voice import" do
      let(:stt) { double("stt") }

      before do
        allow(Clacky::Media::Generator).to receive(:new).and_return(stt)
        allow(Clacky::Billing::MediaUsage).to receive(:record)
      end

      it "transcribes one segment and hands the text back" do
        allow(stt).to receive(:generate_transcription)
          .with(audio_base64: "AAA", mime_type: "audio/wav")
          .and_return("success" => true, "text" => " 清明前后采摘 ")

        expect(call(:post, "/transcribe", body: { audio_base64: "AAA", mime_type: "audio/wav;codecs=opus" }))
          .to eq([200, { "text" => "清明前后采摘" }])
        expect(Clacky::Billing::MediaUsage).to have_received(:record).with(hash_including("success" => true), kind: "stt")
      end

      it "reports a missing STT model as a settings gap, not a failure" do
        allow(stt).to receive(:generate_transcription).and_return("success" => false, "error_type" => "not_configured")

        status, data = call(:post, "/transcribe", body: { audio_base64: "AAA" })
        expect(status).to eq(422)
        expect(data["error_type"]).to eq("stt_not_configured")
        expect(Clacky::Billing::MediaUsage).not_to have_received(:record)
      end

      it "rejects a segment with no audio" do
        expect(call(:post, "/transcribe", body: { mime_type: "audio/wav" })).to eq([422, { "error" => "audio_base64 required" }])
      end

      it "asks for a chat model before tidying up a transcript" do
        status, data = call(:post, "/summarize", body: { text: "嗯那个 今天讲一下 就是 采摘" })
        expect(status).to eq(422)
        expect(data["error_type"]).to eq("llm_not_configured")
      end

      it "rewrites the transcript with the current chat model" do
        config = double("config",
                        client_options: { api_key: "sk-test", base_url: "https://api.example.com", model: "m" },
                        model_name: "m")
        server = double("server")
        server.instance_variable_set(:@agent_config, config)
        client = double("client", send_message: "今天讲一下采摘。")
        allow(Clacky::Client).to receive(:new).and_return(client)

        expect(call(:post, "/summarize", body: { text: "嗯那个 今天讲一下 就是 采摘" }, http_server: server))
          .to eq([200, { "text" => "今天讲一下采摘。" }])
        expect(client).to have_received(:send_message) do |prompt, model:, max_tokens:|
          expect(prompt).to include("嗯那个 今天讲一下 就是 采摘")
          expect(model).to eq("m")
          expect(max_tokens).to be > 0
        end
      end
    end

    it "creates, lists, reads and updates entries" do
      status, data = call(:post, "/entry", body: { folder: "产品", title: "青岚茶", body: "清明采摘" })
      expect(status).to eq(200)
      path = data["entry"]["path"]
      expect(path).to eq("产品/青岚茶.md")

      _, list = call(:get, "/entries")
      expect(list).to include("enabled" => true, "folders" => ["产品"])
      expect(list["entries"].first).to include("path" => path, "title" => "青岚茶", "folder" => "产品", "chars" => 4)

      _, one = call(:get, "/entry", query: { "path" => path })
      expect(one["entry"]["body"]).to eq("清明采摘")

      call(:post, "/entry", body: { path: path, title: "青岚茶", body: "改过" })
      expect(store.load(path).body.strip).to eq("改过")
    end

    it "manages folders and moves entries" do
      expect(call(:post, "/folder", body: { parent: "", name: "书" })).to eq([200, { "ok" => true, "folder" => "书" }])
      expect(call(:post, "/folder", body: { parent: "书", name: "第一章" }).last["folder"]).to eq("书/第一章")
      expect(call(:post, "/folder", body: { parent: "书", name: "第一章" })).to eq([422, { "error" => "already exists" }])

      rel = store.save(title: "起源", body: "x")
      expect(call(:post, "/move", body: { path: rel, folder: "书/第一章" }).last["path"]).to eq("书/第一章/起源.md")
      expect(call(:post, "/folder/rename", body: { folder: "书", name: "青岚茶志" }).last["folder"]).to eq("青岚茶志")
      expect(store.load("青岚茶志/第一章/起源.md")).not_to be_nil

      fake = double("trash dir", trash_dir: trash)
      allow(Clacky::TrashDirectory).to receive(:new).with(File.expand_path(root)).and_return(fake)
      qs = URI.encode_www_form(folder: "青岚茶志")
      expect(call(:delete, "/folder", query: {}, query_string: qs).first).to eq(200)
      expect(store.entries).to be_empty
      expect(call(:delete, "/folder", query: {}, query_string: "folder=").first).to eq(422)
    end

    it "rejects paths outside entries/ with 422" do
      status, data = call(:get, "/entry", query: { "path" => "../kb.yml" })
      expect(status).to eq(422)
      expect(data["error"]).to match(/\.md|escapes/)
      expect(call(:post, "/entry", body: { path: "../../x.md", title: "x" }).first).to eq(422)
    end

    it "deletes into the trash, reading path from the raw query string (WEBrick leaves req.query empty on DELETE)" do
      rel = store.save(folder: "分类", title: "测试", body: "x")
      fake = double("trash dir", trash_dir: trash)
      allow(Clacky::TrashDirectory).to receive(:new).with(File.expand_path(root)).and_return(fake)
      qs = URI.encode_www_form(path: rel)
      expect(call(:delete, "/entry", query: {}, query_string: qs).first).to eq(200)
      expect(store.entries).to be_empty
      expect(Dir.glob(File.join(trash, "*.metadata.json")).size).to eq(1)
    end

    it "returns ranked hits with the injected top_k for test search" do
      store.save(folder: "产品", title: "青岚茶", body: "冲泡水温 95 度。")
      store.save(title: "门楼", body: "振成楼门楼建于 1912 年。")
      status, data = call(:post, "/search", body: { query: "水温多少" })
      expect(status).to eq(200)
      expect(data["top_k"]).to eq(10)
      expect(data["hits"].map { |h| h["title"] }).to eq(["青岚茶"])
      expect(data["hits"].first).to include("path" => "产品/青岚茶.md", "folder" => "产品")
    end

    it "reads and replaces the recall test question list" do
      expect(call(:get, "/cases").last).to eq("cases" => [])

      status, data = call(:post, "/cases", body: { cases: ["开放时间？", "开放时间？", "门票"] })
      expect(status).to eq(200)
      expect(data["cases"]).to eq(["开放时间？", "门票"])
      expect(call(:get, "/cases").last["cases"]).to eq(["开放时间？", "门票"])

      expect(call(:post, "/cases", body: { cases: "nope" })).to eq([422, { "error" => "cases must be an array" }])
    end

    def preview(name, data)
      file = data.b
      file.define_singleton_method(:filename) { name }
      route = handler_class.routes.find { |r| r.method == :post && r.pattern == "/preview" }
      req = double("request", body: nil, query: { "file" => file })
      handler_class.new(req: req, res: nil, route: route, params: {}, http_server: nil).invoke
      raise "handler did not respond"
    rescue Clacky::ApiExtension::Halt => halt
      [halt.status, JSON.parse(halt.payload)]
    end

    it "previews an uploaded markdown file without saving it, honouring its frontmatter" do
      status, data = preview("manual.md", "---\ntitle: 手册\nsource: 官网\n---\n正文")
      expect(status).to eq(200)
      expect(data).to include("title" => "手册", "source" => "官网", "parsed" => false)
      expect(data["body"].strip).to eq("正文")
      expect(store.entries).to be_empty
    end

    it "rejects unsupported and empty uploads" do
      expect(preview("a.exe", "x").first).to eq(415)
      expect(preview("a.md", "").first).to eq(422)
      expect(store.entries).to be_empty
    end

    it "falls back to the file name as the source when a text file has no frontmatter" do
      status, data = preview("须知.txt", "开放时间")
      expect(status).to eq(200)
      expect(data).to include("title" => "须知", "source" => "须知.txt", "parsed" => false)

      status, data = preview("manual.md", "正文")
      expect(status).to eq(200)
      expect(data).to include("title" => "manual", "source" => "manual.md", "parsed" => false)
    end

    it "previews parsed PDF / Word text with the file name as source" do
      allow(Clacky::Utils::ParserManager).to receive(:setup!)
      allow(Clacky::Utils::ParserManager).to receive(:parse)
        .and_return(success: true, text: "--- Page 1 ---\n第一页\n\n\n\n第二段")
      status, data = preview("手册.pdf", "%PDF-fake")
      expect(status).to eq(200)
      expect(data).to include("title" => "手册", "source" => "手册.pdf", "parsed" => true, "body" => "第一页\n\n第二段")
      expect(store.entries).to be_empty
    end

    def upload(name, data, folder: nil)
      file = data.b
      file.define_singleton_method(:filename) { name }
      query = { "file" => file }
      query["folder"] = folder.b if folder
      route = handler_class.routes.find { |r| r.method == :post && r.pattern == "/upload" }
      req = double("request", body: nil, query: query)
      handler_class.new(req: req, res: nil, route: route, params: {}, http_server: nil).invoke
      raise "handler did not respond"
    rescue Clacky::ApiExtension::Halt => halt
      [halt.status, JSON.parse(halt.payload)]
    end

    it "saves a folder-import upload straight away into its (nested) folder" do
      status, data = upload("起源.md", "清明采摘", folder: "青岚茶志/第一章")
      expect(status).to eq(200)
      expect(data["path"]).to eq("青岚茶志/第一章/起源.md")
      expect(store.load(data["path"]).to_h).to include(title: "起源", folder: "青岚茶志/第一章")
    end

    it "saves a folder-import upload with no folder at the top level" do
      status, data = upload("须知.txt", "开放时间", folder: "")
      expect(status).to eq(200)
      expect(data["path"]).to eq("须知.md")
      expect(store.load(data["path"]).to_h).to include(title: "须知", source: "须知.txt", folder: "")
    end

    it "rejects unsupported and empty folder-import uploads" do
      expect(upload("a.exe", "x").first).to eq(415)
      expect(upload("空.md", "")).to eq([422, { "error" => "empty file" }])
      expect(store.entries).to be_empty
    end
  end

  describe "statistics" do
    let(:stats) { Clacky::Knowledge.stats }
    let(:now) { Time.new(2026, 11, 20, 10, 30, 0, "+08:00") }
    let(:log_path) { File.join(File.expand_path(root), "stats", "2026-11.jsonl") }

    # Hours and days are bucketed in the process's local zone, so the zone has
    # to be pinned: these rows are written with +08:00 wall clock in mind.
    around do |example|
      tz = ENV["TZ"]
      ENV["TZ"] = "Asia/Shanghai"
      example.run
    ensure
      ENV["TZ"] = tz
    end

    # A channel question: one row per ask, attributed to the conversation.
    def ask(question, hits: [], at: now, session: "s1", name: "微信 | 黄土标",
            channel: { platform: "weixin", channel_instance_id: "default", user_id: "u1" })
      stats.record(question: question, hits: hits, session_id: session,
                   session_name: name, channel_info: channel, now: at)
    end

    def report(*args, **kwargs)
      stats.report(*args, **kwargs)
    end

    describe "recording" do
      it "appends one JSON line per question, outside entries/ so it is never indexed" do
        ask("门票多少钱", hits: [{ score: 3.2, folder: "门票·开放/价格" }])
        ask("能带宠物吗")

        expect(File.exist?(log_path)).to be true
        rows = File.readlines(log_path).map { |l| JSON.parse(l) }
        expect(rows.size).to eq(2)
        expect(rows.first).to be_an(Array)
        expect(rows.first.size).to eq(Clacky::Knowledge::Stats::COLUMNS)
        expect(rows.first[Clacky::Knowledge::Stats::N]).to eq(1)
        expect(rows.first[Clacky::Knowledge::Stats::F]).to eq("门票·开放/价格")
        expect(rows.last[Clacky::Knowledge::Stats::N]).to eq(0)
        expect(store.entries).to be_empty
        expect(store.folders).to be_empty
      end

      it "ignores blank questions and splits the log by month" do
        ask("  ")
        ask("昨天的问题", at: Time.new(2026, 10, 31, 9, 0, 0, "+08:00"))
        expect(File.exist?(log_path)).to be false
        ask("今天的问题")
        expect(File.exist?(log_path)).to be true
        expect(File.exist?(File.join(File.expand_path(root), "stats", "2026-10.jsonl"))).to be true
      end
    end

    describe "report" do
      it "counts questions, conversations, answered rate and gaps" do
        ask("门票多少钱", hits: [{ score: 3.0, folder: "门票·开放/价格" }])
        ask("能带宠物吗")
        ask("门票多少钱？", hits: [{ score: 2.0, folder: "门票·开放/价格" }], session: "s2", name: "飞书 | 老李",
            channel: { platform: "feishu", channel_instance_id: "work", user_id: "ou_x" })

        data = report(days: 7, now: now)
        expect(data[:kpi]).to include(total: 3, sessions: 2, hit: 2, gaps: 1, hit_rate: 0.6667)
        expect(data[:themes].first).to include(key: "门票·开放", count: 2)
        expect(data[:themes].last).to include(key: nil, count: 1)
      end

      it "labels a conversation with its newest known name, falling back to the first question" do
        ask("你好", at: now - 300, name: "")
        ask("你好", at: now - 200, name: "微信 | 黄土标")
        ask("开放到几点", session: "s2", name: "", at: now - 100)
        ask("开放到几点", session: "s2", name: "", at: now)

        labels = report(days: 7, now: now)[:sessions].map { |s| [s[:key], s[:name]] }.to_h
        expect(labels["s1"]).to eq("微信 | 黄土标")
        expect(labels["s2"]).to eq("开放到几点")
      end

      it "only reads the month files the range covers, and picks up new rows" do
        ask("九月的问题", at: Time.new(2026, 9, 3, 9, 0, 0, "+08:00"))
        ask("十一月的问题", at: now)

        expect(report(days: 7, now: now)[:kpi][:total]).to eq(1)
        expect(report(days: "all", now: now)[:kpi][:total]).to eq(2)

        ask("又问一个", at: now)
        expect(report(days: 7, now: now)[:kpi][:total]).to eq(2)
      end

      it "filters by conversation and by topic" do
        ask("门票多少钱", hits: [{ score: 3.0, folder: "楹联·匾额/来源" }])
        ask("能带宠物吗", session: "s2", name: "飞书 | 老李", hits: [{ score: 3.0, folder: "门票·开放/规则" }],
                                         channel: { platform: "feishu", channel_instance_id: "work", user_id: "ou_x" })
        ask("有讲解吗", session: "s2", name: "飞书 | 老李",
                       channel: { platform: "feishu", channel_instance_id: "work", user_id: "ou_x" })

        expect(report(days: 7, session: "s2", now: now)[:kpi][:total]).to eq(2)
        expect(report(days: 7, theme: "门票·开放", now: now)[:kpi][:total]).to eq(1)
        unmatched = report(days: 7, theme: Clacky::Knowledge::Stats::NO_THEME, now: now)
        expect(unmatched[:kpi][:total]).to eq(1)
        expect(unmatched[:top].first[:q]).to eq("有讲解吗")

        # Filter menus always offer everything the range contains.
        expect(report(days: 7, session: "s2", now: now)[:filters][:sessions].size).to eq(2)
      end

      it "merges the same question asked in different wording" do
        ["门票多少钱", "门票多少钱？", "门票多少", "请问门票多少钱", "门票多少钱呢？"].each do |q|
          ask(q, hits: [{ score: 1.0, folder: "门票·开放/价格" }])
        end
        ask("能带宠物吗")

        top = report(days: 7, now: now)[:top]
        expect(top.size).to eq(2)
        expect(top.first[:count]).to eq(5)
        expect(top.first[:theme]).to eq("门票·开放")
        expect(Clacky::Knowledge::Stats.new(store).normalize("  请问 门票多少钱？ ")).to eq("门票多少钱")
      end

      it "buckets the trend per day and finds the busiest hour" do
        ask("a", at: Time.new(2026, 11, 18, 9, 0, 0, "+08:00"))
        ask("b", at: Time.new(2026, 11, 18, 15, 0, 0, "+08:00"))
        ask("c", at: Time.new(2026, 11, 19, 15, 30, 0, "+08:00"))

        data = report(days: 7, now: now)
        expect(data[:trend][:bucket]).to eq("day")
        expect(data[:trend][:buckets]).to eql(
          (14..20).map do |d|
            key = format("2026-11-%02d", d)
            { key: key, count: { "2026-11-18" => 2, "2026-11-19" => 1 }[key] || 0 }
          end,
        )
        expect(data[:hours][:peak]).to eq(15)
        expect(data[:hours][:buckets][15][:count]).to eq(2)
      end

      it "keeps silent days in the series so the chart is not one wide bar" do
        ask("a", at: now)

        report(days: 7, now: now)[:trend][:buckets].tap do |buckets|
          expect(buckets.size).to eq(7)
          expect(buckets.last).to eq(key: "2026-11-20", count: 1)
          expect(buckets.first(6).map { |b| b[:count] }).to eq([0, 0, 0, 0, 0, 0])
        end

        expect(report(days: 90, now: now)[:trend][:buckets].size).to be >= 13
        expect(report(days: 365, now: now)[:trend][:bucket]).to eq("month")
        expect(report(days: 365, now: now)[:trend][:buckets].first[:key]).to eq("2025-11")
      end

      it "reports a web question without inventing a conversation source" do
        stats.record(question: "开放时间", hits: [], session_id: "w1", session_name: "测试会话", now: now)
        row = report(days: 7, now: now)
        expect(row[:sessions].first).to include(src: "web", platform: "", name: "测试会话")
        expect(row[:kpi][:sessions]).to eq(1)
      end
    end

    describe "API handler" do
      it "returns the aggregated report for the requested range" do
        ask("门票多少钱", hits: [{ score: 3.0, folder: "门票·开放/价格" }], at: Time.now)
        Clacky::ApiExtension.reset_registry!
        load(File.join(KB_PANEL_EXT_DIR, "api/handler.rb"), true)
        klass = Clacky::ApiExtension.pending_subclasses.last
        route = klass.routes.find { |r| r.method == :get && r.pattern == "/stats" }
        req = double("request", body: nil, query: { "range" => "week" }, query_string: "range=week")
        begin
          klass.new(req: req, res: nil, route: route, params: {}, http_server: nil).invoke
          raise "handler did not respond"
        rescue Clacky::ApiExtension::Halt => halt
          body = JSON.parse(halt.payload)
          expect(body["kpi"]["total"]).to eq(1)
          expect(body["kpi"]["sessions"]).to eq(1)
          expect(body["filters"]["sessions"].first["name"]).to eq("微信 | 黄土标")
          expect(body["trend"]["buckets"]).to be_an(Array)
          expect(body["top"].first["q"]).to eq("门票多少钱")
        end
      ensure
        Clacky::ApiExtension.reset_registry!
      end
    end
  end

  describe "panel toolbar menu affordances" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "flips the Add data source chevron while its menu is open" do
      expect(view).to include(".kb-btn.is-open .kb-chevron { transform: rotate(180deg); }")
      expect(view).to include('btn.classList.add("is-open")')
      expect(view).to include('openMenuBtn.classList.remove("is-open")')
    end
  end

  describe "panel recall-test UI" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "keeps the question list on the server rather than in browser storage" do
      expect(view).to include('call("GET", "/cases")', 'call("POST", "/cases"')
      expect(view).to include("kb-recall-aside")
      expect(view).not_to include("clacky-kb-recall-cases")
    end

    it "defines every recall.cases string in both language blocks" do
      %w[recall.cases
         recall.cases.add
         recall.cases.ph
         recall.cases.empty
         recall.cases.empty.sub
         recall.cases.del
         recall.cases.added
         recall.cases.deleted].each do |key|
        count = view.scan(/"#{Regexp.escape(key)}":/).size
        expect(count).to eq(2), "expected #{key} in both en and zh, found #{count}"
      end
    end
    it "defines every record-audio string in both language blocks" do
      %w[add.rec
         add.rec.desc
         rec.title
         rec.starting
         rec.listening
         rec.stop
         rec.wait
         rec.empty
         rec.hint
         rec.nothing
         rec.sec
         rec.unsupported
         rec.denied
         rec.noDevice
         rec.sttMissing
         rec.segFailed
         rec.confirmTitle
         rec.defaultTitle
         rec.source
         rec.fieldTitle
         rec.fieldFolder
         rec.fieldBody
         rec.summarize
         rec.summarizing
         rec.summarized
         rec.restore
         rec.tooLong
         rec.llmMissing
         rec.sumFailed
         rec.save].each do |key|
        count = view.scan(/"#{Regexp.escape(key)}":/).size
        expect(count).to eq(2), "expected #{key} in both en and zh, found #{count}"
      end
    end

    it "records through the shared browser recorder and saves via /entry" do
      expect(view).to include('call("POST", "/transcribe"', 'call("POST", "/summarize"')
      expect(view).to include("Clacky.AudioRecorder")
      expect(view).to include('source: t("rec.source")')
    end

    it "refuses backdrop and Escape dismissal of the recorder dialog" do
      expect(view).to include("const dismissable = !(options && options.dismissable === false);")
      expect(view).to match(/if \(dismissable\) \{[\s\S]{0,300}?overlay\.addEventListener\("mousedown"/)
      expect(view).to match(/modal\("kb-modal-rec",[\s\S]{0,400}?\{ dismissable: false \}\);/)
    end

    it "drives the folder picker with the shared CustomSelect component" do
      expect(view).to include("CustomSelect.init({ trigger, dropdown, portal: true")
      expect(view).not_to include("el(\"select\"")
    end
  end

  describe "panel agent-tool settings UI" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "exposes a positive switch from the header actions, in both languages" do
      expect(view).to include('t("btn.settings")', 't("set.allTools")')
      expect(view).to include('"btn.settings": "Settings"', '"btn.settings": "设置"')
      expect(view).to include('"set.allTools": "Allow every tool"', '"set.allTools": "允许使用全部工具"')
    end

    it "defaults to on, so the unrestricted state is what a user sees first" do
      expect(view).to include('(await call("GET", "/settings")).allow_all_tools !== false')
    end

    it "keeps one description of what turning it off does, instead of rewording it per state" do
      expect(view).to include('t("set.allTools.desc")')
      expect(view).to include('"set.allTools.desc": "关闭后，该 Agent 只能检索和阅读这里的资料')
      expect(view).not_to include("set.allTools.on", "set.allTools.off")
    end

    it "reads and writes the setting through the API and says it lands on new sessions" do
      expect(view).to include('call("GET", "/settings")', 'call("POST", "/settings", { allow_all_tools: allowAll })')
      expect(view).to include('"set.saved": "已保存，新会话生效。"')
      expect(view).to include(".kb-switch.on { background: var(--color-accent-primary); }")
    end
  end

  describe "panel statistics UI" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "opens the report as a dialog from the header actions, not the folder navigation" do
      expect(view).to include('el("div", { class: "kb-head-actions" }, [statsBtn, recallBtn, addSourceButton(), settingsBtn])')
      expect(view).to include('t("stats.entry")')
      expect(view).to include("function openStats()", 'modal("kb-modal-stats"', "document.body.appendChild(overlay)")
      expect(view).to include(".kb-modal-stats { width: min(96vw, 1000px); height: min(90vh, 820px); }")
      expect(view).not_to include("kb-nav-sep")
      expect(view).not_to include("state.view")
      expect(view).not_to include("statsPane")
    end

    it "rebuilds the dialog whenever the filter set on screen no longer matches the answer" do
      expect(view).to match(/const sig = state\.stats \? JSON\.stringify\(state\.stats\.filters\) : "";/)
      expect(view).to match(/if \(state\.stats && sig !== state\.statsFiltersSig\) \{\n      state\.statsFiltersSig = sig;\n      drawStatsModal\(\);/)
      expect(view).to include('el("div", { class: "kb-stats-bar" }, [rangePicker, sessionPicker, themePicker])')
    end

    it "drops an answer that a newer range or filter change has superseded" do
      expect(view).to include("const seq = ++state.statsSeq;")
      expect(view.scan("if (seq !== state.statsSeq) return;").size).to eq(2)
    end

    it "keeps the conversation and topic dropdowns in step with the range" do
      script = File.expand_path("../support/knowledge_stats_filters_test.js", __dir__)
      output, status = Open3.capture2e("node", script)
      expect(status.success?).to be(true), output
    end

    it "drops the conversation and topic dropdowns when the dialog closes" do
      expect(view).to match(/if \(window\.CustomSelect && window\.CustomSelect\.closeAll\) window\.CustomSelect\.closeAll\(\);/)
    end

    it "refetches on every open instead of reusing the previous answer" do
      expect(view).to match(/state\.statsKey = "";\n    drawStatsModal\(\);\n    loadStats\(\);/)
    end

    it "defines every stats string in both language blocks" do
      %w[stats.entry
         stats.title
         stats.sub
         stats.range.today
         stats.range.week
         stats.range.month
         stats.range.all
         stats.allSessions
         stats.allThemes
         stats.unmatched
         stats.kpi.total
         stats.kpi.sessions
         stats.kpi.hit
         stats.kpi.hit.sub
         stats.kpi.gaps
         stats.trend
         stats.unit.day
         stats.unit.week
         stats.unit.month
         stats.themes
         stats.top
         stats.gaps
         stats.gaps.sub
         stats.hours
         stats.peak
         stats.sessions
         stats.col.question
         stats.col.topic
         stats.col.times
         stats.col.last
         stats.col.session
         stats.col.days
         stats.empty
         stats.gaps.empty
         stats.src.web
         stats.pf.feishu
         stats.pf.weixin].each do |key|
        count = view.scan(/"#{Regexp.escape(key)}":/).size
        expect(count).to eq(2), "expected #{key} in both en and zh, found #{count}"
      end
    end

    it "reloads from /stats with the range, conversation and topic filters" do
      expect(view).to include('call("GET", `/stats?range=${encodeURIComponent(state.range)}`')
      expect(view).to include("&session=${encodeURIComponent(state.statsSession)}")
      expect(view).to include("&theme=${encodeURIComponent(state.statsTheme)}")
      expect(view).to include("function loadStats()")
    end

    it "uses the shared CustomSelect for the filters and never a native select" do
      expect(view).to include("const picker = (items, selected, onSelect) => selectBox(items, selected, onSelect).wrapper;")
      expect(view).not_to include('el("select"')
    end
  end

  describe "shared audio recorder" do
    let(:recorder) { File.read(File.expand_path("../../lib/clacky/web/lib/audio-recorder.js", __dir__)) }
    let(:index) { File.read(File.expand_path("../../lib/clacky/web/index.html", __dir__)) }

    it "is loaded by the web UI and exposes the documented API" do
      expect(index).to include('<script src="/lib/audio-recorder.js"></script>')
      %w[secure supported getSupportedMime encode start].each do |name|
        expect(recorder).to include("#{name}: #{name}")
      end
      expect(recorder).to include('err.code = secure() ? "unsupported" : "insecure_context"')
    end
  end
end
