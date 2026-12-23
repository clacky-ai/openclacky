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

    it "keeps the dragged order per level and sorts whatever was never dragged by name" do
      %w[甲 乙 丙].each { |f| store.create_folder("", f) }
      store.create_folder("甲", "第一章")
      store.create_folder("甲", "第二章")

      expect(store.folder_order).to eq({})
      store.save_folder_order("", %w[丙 甲])
      expect(store.order_path).to eq(File.join(File.expand_path(root), "order.json"))
      expect(store.folders).to eq(%w[丙 甲 甲/第一章 甲/第二章 乙])

      # One level only: dragging the roots must not touch the chapters inside.
      store.save_folder_order("甲", %w[第二章 第一章])
      expect(store.folders).to eq(%w[丙 甲 甲/第二章 甲/第一章 乙])
      expect(store.folder_order).to eq("/" => %w[丙 甲], "甲" => %w[第二章 第一章])

      # The temp file used for the atomic write is gone.
      expect(Dir.glob(File.join(root, "order.json*"))).to eq([store.order_path])
      expect(store.entries).to be_empty
    end

    it "ignores a corrupt order file instead of raising" do
      store.create_folder("", "甲")
      store.create_folder("", "乙")
      FileUtils.mkdir_p(root)
      File.write(store.order_path, "{not json")
      expect(store.folder_order).to eq({})
      expect(store.folders).to eq(%w[乙 甲])

      File.write(store.order_path, JSON.generate(["甲", "乙"]))
      expect(store.folder_order).to eq({})

      File.write(store.order_path, JSON.generate("" => ["乙", " 乙 ", "", nil, "甲"]))
      expect(store.folder_order).to eq("/" => %w[乙 甲])
    end

    it "reads the old top-level \"\" key and prefers \"/\" when both are present" do
      store.create_folder("", "甲")
      store.create_folder("", "乙")
      FileUtils.mkdir_p(root)

      File.write(store.order_path, JSON.generate("" => %w[乙 甲]))
      expect(store.folder_order).to eq("/" => %w[乙 甲])
      expect(store.folders).to eq(%w[乙 甲])

      File.write(store.order_path, JSON.generate("" => %w[乙 甲], "/" => %w[甲 乙]))
      expect(store.folder_order).to eq("/" => %w[甲 乙])
      expect(store.folders).to eq(%w[甲 乙])

      # Saving rewrites the file under "/" only, dropping the legacy key.
      store.save_folder_order("", %w[甲 乙])
      expect(JSON.parse(File.read(store.order_path))).to eq("/" => %w[甲 乙])
    end
  end

  describe "recall test cases" do
    it "starts empty and keeps the list beside kb.yml, outside entries/" do
      expect(store.recall_cases).to eq([])

      expect(store.save_recall_cases([" 开放时间？ ", "", "开放时间？", "门票多少"]))
        .to eq([{ "q" => "开放时间？" }, { "q" => "门票多少" }])
      expect(store.cases_path).to eq(File.join(File.expand_path(root), "recall_cases.json"))
      expect(store.entries).to be_empty
      expect(store.folders).to be_empty
      expect(store.recall_cases).to eq([{ "q" => "开放时间？" }, { "q" => "门票多少" }])
    end

    it "ignores a corrupt or unexpected file instead of raising" do
      FileUtils.mkdir_p(root)
      File.write(store.cases_path, "{not json")
      expect(store.recall_cases).to eq([])

      File.write(store.cases_path, JSON.generate("cases" => ["a", 2, nil]))
      expect(store.recall_cases).to eq([{ "q" => "a" }, { "q" => "2" }])
    end

    it "reads the old string-only list as question-only cases" do
      FileUtils.mkdir_p(root)
      File.write(store.cases_path, JSON.generate(["旧问题"]))
      expect(store.recall_cases).to eq([{ "q" => "旧问题" }])
    end

    it "keeps the grading fields and drops unknown or blank ones" do
      saved = store.save_recall_cases([{
        "q" => " 林鸿超当过什么官？ ",
        "expect" => ["振成楼/林鸿超.md\n", ""],
        "must" => "众议院议员, 1913 年当选",
        "forbid" => "中央参议员、省政府参议员",
        "type" => "易混淆",
        "junk" => "ignored"
      }])
      expect(saved).to eq([{
        "q" => "林鸿超当过什么官？",
        "expect" => ["振成楼/林鸿超.md"],
        "must" => ["众议院议员", "1913 年当选"],
        "forbid" => ["中央参议员", "省政府参议员"],
        "type" => "易混淆"
      }])
    end

    it "refuses to drop questions when the list is over the cap" do
      max = Clacky::Knowledge::Store::MAX_CASES
      expect { store.save_recall_cases((1..(max + 5)).map { |i| "q#{i}" }) }
        .to raise_error(ArgumentError, /at most #{max}/)
      expect(store.recall_cases).to eq([])
    end

    it "caps each question's length" do
      chars = Clacky::Knowledge::Store::MAX_CASE_CHARS
      expect(store.save_recall_cases(["字" * (chars + 50)]).first["q"].length).to eq(chars)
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
      # WEBrick always carries the raw query string; derive it from `query` when
      # a test only passes the parsed hash.
      query_string = URI.encode_www_form(query) if query_string.nil? && query.any?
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
        client_opts = nil
        allow(Clacky::Client).to receive(:new) { |_key, **kwargs| client_opts = kwargs; client }

        expect(call(:post, "/summarize", body: { text: "嗯那个 今天讲一下 就是 采摘" }, http_server: server))
          .to eq([200, { "text" => "今天讲一下采摘。" }])
        # The summarize call never retries, so it must not get the retrying error copy.
        expect(client_opts[:retry_hint]).to be(false)
        expect(client).to have_received(:send_message) do |prompt, model:, max_tokens:|
          expect(prompt).to include("嗯那个 今天讲一下 就是 采摘")
          expect(model).to eq("m")
          expect(max_tokens).to be > 0
        end
      end
    end

    # Extracted documents lose their paragraph breaks; the rules fix the common
    # case, the model only fills in what a rule cannot read.
    describe "paragraph refinement" do
      let(:config) do
        double("config",
               client_options: { api_key: "sk-test", base_url: "https://api.example.com", model: "m" },
               model_name: "m")
      end
      let(:server) do
        double("server").tap { |s| s.instance_variable_set(:@agent_config, config) }
      end
      let(:flat) { "第一句。第二句。" }
      let(:wrapped) { "第一句。\n第二句。" }

      it "asks for a chat model before refining anything" do
        status, data = call(:post, "/format", body: { "text" => flat })
        expect(status).to eq(422)
        expect(data["error_type"]).to eq("llm_not_configured")
      end

      it "keeps the model's layout when the wording is untouched" do
        allow(Clacky::Client).to receive(:new)
          .and_return(double("client", send_message: "第一句。\n\n第二句。"))

        expect(call(:post, "/format", body: { "text" => wrapped }, http_server: server))
          .to eq([200, { "text" => "第一句。\n\n第二句。", "rewritten" => 1, "rejected" => 0,
                         "failed" => 0, "pieces" => 1 }])
      end

      # Reasoning models burn most of the budget before the first output token,
      # so a small cap comes back as an empty string on a normal page.
      it "gives the model room to think before it answers" do
        budgets = []
        client = double("client")
        allow(Clacky::Client).to receive(:new).and_return(client)
        allow(client).to receive(:send_message) do |_prompt, **opts|
          budgets << opts[:max_tokens]
          "第一句。\n\n第二句。"
        end

        call(:post, "/format", body: { "text" => wrapped }, http_server: server)
        expect(budgets).to eq([16_384])
      end

      it "reports an empty model answer as a failure, not as an edit" do
        allow(Clacky::Client).to receive(:new)
          .and_return(double("client", send_message: ""))

        status, data = call(:post, "/format", body: { "text" => wrapped }, http_server: server)
        expect(status).to eq(200)
        expect(data["failed"]).to eq(1)
        expect(data["rejected"]).to eq(0)
        expect(data["text"]).to eq("第一句。\n\n第二句。")
      end

      it "throws away a model answer that edits the text and falls back to the rules" do
        allow(Clacky::Client).to receive(:new)
          .and_return(double("client", send_message: "第一句。另一句。"))

        status, data = call(:post, "/format", body: { "text" => wrapped }, http_server: server)
        expect(status).to eq(200)
        expect(data["rejected"]).to eq(1)
        expect(data["rewritten"]).to eq(0)
        expect(data["failed"]).to eq(0)
        expect(data["text"]).to eq("第一句。\n\n第二句。")
      end

      it "feeds a long body to the model in pieces" do
        long = "开篇。\n\n#{'内容。' * 2000}"
        prompts = []
        client = double("client")
        allow(Clacky::Client).to receive(:new).and_return(client)
        allow(client).to receive(:send_message) do |prompt, *_rest|
          prompts << prompt
          prompt.split("原文：\n", 2).last
        end

        status, data = call(:post, "/format", body: { "text" => long }, http_server: server)
        expect(status).to eq(200)
        expect(prompts.size).to be > 1
        expect(data["text"].gsub(/\s+/, "")).to eq(long.gsub(/\s+/, ""))
      end

      it "rejects a body too large for one click" do
        status, _ = call(:post, "/format", body: { "text" => "字" * (handler_class::MAX_FORMAT_CHARS + 1) }, http_server: server)
        expect(status).to eq(422)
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

    it "saves the dragged folder order and returns it with the listing" do
      store.create_folder("", "甲")
      store.create_folder("", "乙")
      expect(call(:post, "/order", body: { parent: "", order: %w[乙 甲] })).to eq([200, { "ok" => true }])

      _, list = call(:get, "/entries")
      expect(list["folders"]).to eq(%w[乙 甲])
      expect(list["folder_order"]).to eq("/" => %w[乙 甲])
      expect(call(:post, "/order", body: { parent: "", order: "nope" }))
        .to eq([422, { "error" => "order must be an array" }])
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
      status, data = call(:post, "/search", body: { query: "水温" })
      expect(status).to eq(200)
      expect(data["top_k"]).to eq(Clacky::Knowledge::DEFAULT_TOP_K)
      expect(data["terms"]).to eq(["水温"])
      expect(data["hits"].map { |h| h["title"] }).to eq(["青岚茶"])
      # Default mode is the agent's bigram search, so the recall test finds a
      # question's passage even though it is not verbatim in the text.
      expect(call(:post, "/search", body: { query: "水温多少" }).last["hits"].map { |h| h["title"] })
        .to eq(["青岚茶"])
      expect(data["hits"].first).to include("path" => "产品/青岚茶.md", "folder" => "产品")
      expect(data["hits"].first["chars"]).to be > 0
      expect(data["hits"].first["updated_at"]).to match(/\A\d{4}-\d{2}-\d{2}T/)
    end

    it "matches the panel filter's phrase mode verbatim only" do
      store.save(folder: "产品", title: "青岚茶", body: "冲泡水温 95 度。")

      status, data = call(:post, "/search", body: { query: "水温", mode: "phrase" })
      expect(status).to eq(200)
      expect(data["terms"]).to eq(["水温"])
      expect(data["hits"].map { |h| h["title"] }).to eq(["青岚茶"])
      # The whole query is the phrase: "水温多少" does not fall back to "水温".
      expect(call(:post, "/search", body: { query: "水温多少", mode: "phrase" }).last)
        .to include("terms" => ["水温多少"], "hits" => [])
      expect(call(:post, "/search", body: { query: "在哪里", mode: "phrase" }).last["terms"]).to eq(["在哪里"])
    end

    it "sends a row excerpt plus the whole matched passage the row expands into" do
      # Three paragraphs: the answer sits in a chunk of its own, so the passage
      # is longer than the row excerpt yet shorter than the whole document.
      filler = "土楼营造技艺与客家民俗。" * 20
      body = "#{filler}\n\n四水归堂是天井四面屋顶向内的做法。\n\n#{filler}"
      store.save(folder: "建筑", title: "天井", body: body)
      status, data = call(:post, "/search", body: { query: "四水归堂", mode: "phrase" })
      expect(status).to eq(200)
      hit = data["hits"].first
      # The row shows a short window that starts just before the match ...
      expect(hit["excerpt"].length).to be <= Clacky::Knowledge::EXCERPT_CHARS + 2
      expect(hit["excerpt"].index("四水归堂")).to be <= Clacky::Knowledge::EXCERPT_LEAD + 1
      # ... and expands into the whole chunk, not the document, without a second
      # request: one card must never open the entire entry.
      expect(hit["snippet"]).to include("四水归堂")
      expect(hit["snippet"].length).to be <= Clacky::Knowledge::Index::CHUNK_CHARS
      expect(hit["snippet"].length).to be > hit["excerpt"].length
      expect(hit["snippet"]).not_to eq(body)
      expect(hit).not_to include("text")
    end

    it "caps a panel-sized search at 50 hits" do
      60.times { |i| store.save(folder: "书", title: "篇#{i}", body: "客家土楼 第#{i} 段") }
      status, data = call(:post, "/search", body: { query: "客家土楼", limit: 999, mode: "phrase" })
      expect(status).to eq(200)
      expect(data["hits"].size).to eq(50)
    end

    it "reads and replaces the recall test question list" do
      expect(call(:get, "/cases").last).to eq("cases" => [])

      status, data = call(:post, "/cases", body: { cases: ["开放时间？", "开放时间？", "门票"] })
      expect(status).to eq(200)
      expect(data["cases"]).to eq([{ "q" => "开放时间？" }, { "q" => "门票" }])
      expect(call(:get, "/cases").last["cases"]).to eq([{ "q" => "开放时间？" }, { "q" => "门票" }])

      expect(call(:post, "/cases", body: { cases: "nope" })).to eq([422, { "error" => "cases must be an array" }])
    end

    it "rejects a list over the cap instead of truncating it" do
      max = Clacky::Knowledge::Store::MAX_CASES
      status, data = call(:post, "/cases", body: { cases: (1..(max + 1)).map { |i| "q#{i}" } })
      expect(status).to eq(422)
      expect(data["error"]).to match(/at most #{max}/)
    end

    it "grades saved questions against the retriever" do
      store.save(folder: "振成楼", title: "林鸿超", body: "林鸿超 曾任 中央众议院议员，1913 年当选。")
      store.save(folder: "客家", title: "酿豆腐", body: "客家酿豆腐 是传统菜，豆腐夹肉馅。")
      store.save_recall_cases([
        { "q" => "林鸿超 曾任", "expect" => ["林鸿超"], "must" => ["众议院议员"] },
        { "q" => "客家酿豆腐", "expect" => ["不存在的条目.md"] },
        { "q" => "完全无关的问题 xyz" }
      ])

      status, data = call(:post, "/cases/run", body: {})
      expect(status).to eq(200)
      expect(data).to include("total" => 3, "passed" => 1, "missed" => 1, "unchecked" => 0,
                              "recalled" => 2, "no_hits" => 1)
      expect(data["recalled"] + data["no_hits"]).to eq(data["total"])
      expect(data["passed"] + data["missed"] + data["unchecked"]).to eq(data["recalled"])
      expect(data["top_k"]).to eq(Clacky::Knowledge.top_k)

      rows = data["results"]
      expect(rows[0]).to include("status" => "pass", "matched" => ["林鸿超"], "missing" => [])
      expect(rows[0]["hits"].first).to include("title" => "林鸿超", "path" => "振成楼/林鸿超.md")
      expect(rows[1]).to include("status" => "miss", "missing" => ["不存在的条目.md"])
      expect(rows[2]["status"]).to eq("unchecked")
    end

    it "keeps a question that found nothing out of the grading counts" do
      store.save(title: "青岚茶", body: "冲泡水温 95 度。")
      store.save_recall_cases([{ "q" => "zzz qqq" }, { "q" => "水温" }])

      _, data = call(:post, "/cases/run", body: {})
      expect(data["total"]).to eq(2)
      expect(data["no_hits"]).to eq(1)
      expect(data["recalled"]).to eq(1)
      expect(data["unchecked"]).to eq(1)
      expect(data["results"][0]["hits"]).to eq([])
    end

    it "runs only the requested indexes" do
      store.save(title: "青岚茶", body: "冲泡水温 95 度。")
      store.save_recall_cases([{ "q" => "水温" }, { "q" => "门票" }])
      _, data = call(:post, "/cases/run", body: { "indexes" => [1] })
      expect(data["total"]).to eq(1)
      expect(data["results"].first).to include("index" => 1, "q" => "门票")
    end

    describe "answer grading" do
      let(:config) do
        double("config",
               client_options: { api_key: "sk-test", base_url: "https://api.example.com", model: "m" },
               model_name: "m")
      end
      let(:server) { double("server").tap { |s| s.instance_variable_set(:@agent_config, config) } }

      # The answer comes from the first call and the verdict from the second;
      # both share one stubbed client, which hands the replies out in order.
      def answer_with(text, verdict: nil)
        judge = if verdict.is_a?(String) || verdict.is_a?(Exception)
                  verdict
                else
                  JSON.generate(verdict || { missing: [], violated: [] })
                end
        replies = [text, judge]
        client = double("client")
        allow(client).to receive(:send_message) do
          reply = replies.shift
          raise reply if reply.is_a?(Exception)
          reply
        end
        allow(Clacky::Client).to receive(:new).and_return(client)
      end

      before do
        store.save(folder: "振成楼", title: "林鸿超",
                   body: "林鸿超 曾任 中央众议院议员，1913 年当选，并非中央参议员。")
        store.save_recall_cases([
          { "q" => "林鸿超 官职", "expect" => ["林鸿超"], "must" => ["众议院议员"], "forbid" => ["中央参议员"] },
          { "q" => "林鸿超 生卒年", "must" => ["1883"] },
          { "q" => "完全无关的问题 xyz" }
        ])
      end

      it "asks for a chat model first" do
        status, data = call(:post, "/cases/grade", body: {})
        expect(status).to eq(422)
        expect(data["error_type"]).to eq("llm_not_configured")
      end

      it "passes a reply that states the required fact without the forbidden one" do
        answer_with("林鸿超曾任中华民国第一届国会众议院议员。")

        status, data = call(:post, "/cases/grade", body: { "indexes" => [0] }, http_server: server)
        expect(status).to eq(200)
        expect(data).to include("total" => 1, "correct" => 1, "wrong" => 0)
        expect(data["results"].first).to include("verdict" => "correct", "missing" => [], "violated" => [])
        expect(data["results"].first["answer"]).to include("众议院议员")
      end

      it "fails a reply that invents a fact listed as forbidden" do
        answer_with("林鸿超是中央参议员，1913 年当选。",
                    verdict: { "missing" => ["众议院议员"], "violated" => ["中央参议员"] })

        _, data = call(:post, "/cases/grade", body: { "indexes" => [0] }, http_server: server)
        expect(data).to include("correct" => 0, "wrong" => 1)
        expect(data["results"].first).to include("verdict" => "wrong", "violated" => ["中央参议员"],
                                                 "missing" => ["众议院议员"])
      end

      it "fails a reply that leaves out the required fact" do
        answer_with("林鸿超是福建永定人。", verdict: { "missing" => ["1883"], "violated" => [] })

        _, data = call(:post, "/cases/grade", body: { "indexes" => [1] }, http_server: server)
        expect(data["results"].first).to include("verdict" => "wrong", "missing" => ["1883"])
      end

      it "trusts the judge when a forbidden phrase is mentioned only to deny it" do
        answer_with("林鸿超曾任众议院议员，并非中央参议员。")

        _, data = call(:post, "/cases/grade", body: { "indexes" => [0] }, http_server: server)
        expect(data["results"].first).to include("verdict" => "correct", "violated" => [], "missing" => [])
      end

      it "drops terms the judge returns that the question never declared" do
        answer_with("林鸿超曾任众议院议员。",
                    verdict: { "missing" => ["2000"], "violated" => ["参议院"] })

        _, data = call(:post, "/cases/grade", body: { "indexes" => [0] }, http_server: server)
        expect(data["results"].first).to include("verdict" => "correct", "missing" => [], "violated" => [])
      end

      it "marks a row as an error when the verdict is not readable" do
        answer_with("林鸿超是福建永定人。", verdict: "sorry, I cannot help with that")

        _, data = call(:post, "/cases/grade", body: { "indexes" => [0] }, http_server: server)
        expect(data).to include("correct" => 0, "wrong" => 0, "failed" => 1)
        expect(data["results"].first).to include("verdict" => "error")
      end

      it "marks a row as an error when the judge call fails" do
        answer_with("林鸿超是福建永定人。", verdict: RuntimeError.new("boom"))

        _, data = call(:post, "/cases/grade", body: { "indexes" => [0] }, http_server: server)
        expect(data).to include("correct" => 0, "wrong" => 0, "failed" => 1)
        expect(data["results"].first).to include("verdict" => "error", "error" => "boom")
      end

      it "leaves a question with no rules unchecked instead of calling the model" do
        expect(Clacky::Client).not_to receive(:new)

        _, data = call(:post, "/cases/grade", body: { "indexes" => [2] }, http_server: server)
        expect(data).to include("total" => 1, "correct" => 0, "wrong" => 0, "unchecked" => 1)
        expect(data["results"].first["verdict"]).to eq("unchecked")
      end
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
        .and_return(success: true, text: "--- Page 1 ---\n第一页\n\n\n\n第二段",
                    body: "--- Page 1 ---\n第一页\n\n\n\n第二段")
      status, data = preview("手册.pdf", "%PDF-fake")
      expect(status).to eq(200)
      expect(data).to include("title" => "手册", "source" => "手册.pdf", "parsed" => true, "body" => "第一页\n\n第二段")
      expect(store.entries).to be_empty
    end

    it "rejects a PDF that is nothing but scanned images" do
      allow(Clacky::Utils::ParserManager).to receive(:setup!)
      allow(Clacky::Utils::ParserManager).to receive(:parse)
        .and_return(success: true, text: "--- Notice ---\n\nAll 3 pages are scanned images.", body: "")

      status, data = preview("扫描件.pdf", "%PDF-fake")
      expect(status).to eq(422)
      expect(data["error"]).to match(/no text found/)
      expect(store.entries).to be_empty
    end

    it "restores the paragraphs of a PDF that arrives as one unbroken line" do
      long = "振成楼建于民国元年。#{'楼内共有两百余间房，按八卦布局排列。' * 60}"
      allow(Clacky::Utils::ParserManager).to receive(:setup!)
      allow(Clacky::Utils::ParserManager).to receive(:parse)
        .and_return(success: true, text: long, body: long)

      status, data = preview("长文.pdf", "%PDF-fake")
      expect(status).to eq(200)
      expect(data["reflowed"]).to be true
      expect(data["body"].split(/\n\s*\n/).size).to be > 1
      expect(data["body"].gsub(/\s+/, "")).to eq(long.gsub(/\s+/, ""))
    end

    it "leaves text files alone — their paragraphs are already the author's" do
      status, data = preview("须知.txt", "第一段。\n第二段。")
      expect(status).to eq(200)
      expect(data).not_to include("reflowed")
      expect(data["body"].force_encoding("UTF-8")).to include("第一段。\n第二段。")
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

    describe "agent settings" do
      before do
        stub_const("Clacky::ExtensionLoader::DATA_DIR", File.join(root, "ext-data"))
        allow(Clacky::ExtensionLoader).to receive(:disabled?).with("advisor").and_return(false)
        allow(Clacky::AgentProfile).to receive(:load).with("knowledge") do
          agents = Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]
          entry = agents.is_a?(Hash) ? agents["knowledge"] : nil
          double("profile", tools_restricted?: entry.is_a?(Hash) && entry.key?("tools_allow"))
        end
      end

      it "defaults to every tool allowed and follow-up suggestions off" do
        expect(call(:get, "/settings")).to eq(
          [200, { "allow_all_tools" => true, "follow_up_questions" => false, "follow_up_available" => true }]
        )
      end

      it "reports follow-up suggestions unavailable while the advisor extension is disabled" do
        allow(Clacky::ExtensionLoader).to receive(:disabled?).with("advisor").and_return(true)
        expect(call(:get, "/settings").last["follow_up_available"]).to be false
      end

      it "stores the restricted whitelist without ask_user whatever the follow-up switch says" do
        call(:post, "/settings", body: { "allow_all_tools" => false, "follow_up_questions" => false })
        entry = Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]["knowledge"]
        expect(entry["tools_allow"]).to eq(%w[kb_search kb_read])
        expect(entry).not_to have_key("follow_up_questions")

        status, data = call(:post, "/settings", body: { "allow_all_tools" => false, "follow_up_questions" => true })
        expect(status).to eq(200)
        expect(data).to eq("allow_all_tools" => false, "follow_up_questions" => true, "follow_up_available" => true)
        entry = Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]["knowledge"]
        expect(entry["tools_allow"]).to eq(%w[kb_search kb_read])
        expect(entry["follow_up_questions"]).to be true

        call(:post, "/settings", body: { "allow_all_tools" => true, "follow_up_questions" => true })
        entry = Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]["knowledge"]
        expect(entry).not_to have_key("tools_allow")
        expect(entry["follow_up_questions"]).to be true
      end

      it "keeps the existing follow-up setting when an older client omits it" do
        call(:post, "/settings", body: { "allow_all_tools" => false, "follow_up_questions" => true })
        status, data = call(:post, "/settings", body: { "allow_all_tools" => false })
        expect(status).to eq(200)
        expect(data["follow_up_questions"]).to be true
        expect(Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]["knowledge"]["tools_allow"])
          .to eq(%w[kb_search kb_read])
      end

      it "rejects non-boolean values" do
        status, = call(:post, "/settings", body: { "allow_all_tools" => "yes", "follow_up_questions" => false })
        expect(status).to eq(422)
        status, = call(:post, "/settings", body: { "allow_all_tools" => true, "follow_up_questions" => "yes" })
        expect(status).to eq(422)
      end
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

      it "strips the channel sender and group-history prefix before logging" do
        ask("[Sender: ou_1]\n门票多少钱")
        ask("[Group chat history (1 messages)]\nou_9: 在吗\n---\n[Sender: ou_1]\n能带宠物吗")

        rows = File.readlines(log_path).map { |l| JSON.parse(l) }
        expect(rows.map { |r| r[Clacky::Knowledge::Stats::Q] }).to eq(["门票多少钱", "能带宠物吗"])
      end

      it "strips the prefix from rows logged before the fix without rewriting the file" do
        FileUtils.mkdir_p(File.dirname(log_path))
        legacy = [
          [(now - 60).to_i, "[Sender: ou_1]\n门票多少钱", "s1", "微信 | 黄土标", "channel", "weixin", "default", "ou_1", 1, 2.0, "门票·开放/价格"],
          [(now - 30).to_i, "[Sender: ou_2]\n门票多少钱", "s2", "微信 | 老李", "channel", "weixin", "default", "ou_2", 1, 2.0, "门票·开放/价格"]
        ]
        File.write(log_path, legacy.map { |r| JSON.generate(r) }.join("\n") + "\n")

        data = report(days: 7, now: now)
        expect(data[:top].first).to include(q: "门票多少钱", count: 2)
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

      it "filters by a percent-encoded non-ASCII topic" do
        ask("燕麦拿铁怎么做", hits: [{ score: 3.0, folder: "咖啡/饮品" }], at: Time.now)
        ask("门票多少钱", hits: [{ score: 3.0, folder: "门票·开放/价格" }], at: Time.now)
        Clacky::ApiExtension.reset_registry!
        load(File.join(KB_PANEL_EXT_DIR, "api/handler.rb"), true)
        klass = Clacky::ApiExtension.pending_subclasses.last
        route = klass.routes.find { |r| r.method == :get && r.pattern == "/stats" }
        # WEBrick hands percent-decoded query values back tagged ASCII-8BIT.
        req = double("request", body: nil,
                     query: { "range" => "week", "theme" => "咖啡".b },
                     query_string: "range=week&theme=%E5%92%96%E5%95%A1")
        begin
          klass.new(req: req, res: nil, route: route, params: {}, http_server: nil).invoke
          raise "handler did not respond"
        rescue Clacky::ApiExtension::Halt => halt
          body = JSON.parse(halt.payload)
          expect(body["kpi"]["total"]).to eq(1)
          expect(body["top"].first["q"]).to eq("燕麦拿铁怎么做")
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

  describe "panel global search" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "searches the whole base and shows where each hit lives" do
      expect(view).to include('"filter.placeholderAll": "Search all documents"',
                              '"filter.placeholderAll": "搜索全部资料"')
      expect(view).to include("drawCrumbs(crumbHost, q)", "kb-search-count", "newFolder.disabled = !!q")
      expect(view).not_to include('newFolder.style.display = q ? "none" : ""')
      expect(view).to include('docs.forEach((e) => list.appendChild(docRow(e, !!f)));')
      expect(view).not_to include('docRow(e, f ? "" : null)')
      expect(view).to include("function pathLabel(e)", "split(\"/\").join(\" / \")")
      expect(view).to include(".kb-filter-input::-webkit-search-cancel-button", ".kb-filter-clear:hover", "clear.hidden = !input.value")
      expect(view).to include('"search.mode.full": "Full text"', '"search.mode.full": "全文"',
                              'call("POST", "/search", { query: q, limit: 50, mode: "phrase" })',
                              "function drawFullRows(list, q)", "function highlight(text, term)",
                              ".kb-filter-mode", ".kb-mode-menu", ".kb-mark")
      expect(view).to include('state.searchMode === "full"')
      script = File.expand_path("../support/knowledge_global_search_test.js", __dir__)
      output, status = Open3.capture2e("node", script)
      expect(status.success?).to be(true), output
    end
  end

  describe "panel folder reordering" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "reorders sibling folders by dragging and saves the level server-side" do
      expect(view).to include('call("POST", "/order"')
      expect(view).to include("kb-dragging", "kb-drop-before", "kb-drop-after")
      # The saved order has to beat the name order, and only inside the level
      # it was dragged in.
      expect(view).to include("state.data.folder_order")
      # "Last updated" sorts by file times, so dragging is off in that mode.
      expect(view).to include('if (state.sort !== "time") sortableRow(row, d, list)')
      script = File.expand_path("../support/knowledge_folder_order_test.js", __dir__)
      output, status = Open3.capture2e("node", script)
      expect(status.success?).to be(true), output
    end
  end

  describe "panel recall-test UI" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "opens on the full test tab and puts it first in the tab bar" do
      bar = view[%r{const tabs = el\("div", \{ class: "kb-recall-tabs" \}, \[(.*?)\]\.map}m, 1]
      expect(bar.index("recall.tab.cases")).to be < bar.index("recall.tab.search")
      expect(view).to include('let tab = "cases";')
    end

    it "keeps the question list on the server rather than in browser storage" do
      expect(view).to include('call("GET", "/cases")', 'call("POST", "/cases"')
      # The set lives beside the search field, not behind a tab, and the tab bar
      # is a plain underlined tab rather than a segmented control that read as
      # a grey blob inside the dialog.
      expect(view).to include("kb-recall-tabs", "kb-recall-tab", "kb-recall-pane")
      expect(view).to include("kb-recall-side", "kb-recall-side-item")
      expect(view).not_to include("segmented-control")
      expect(view).not_to include("kb-recall-aside")
      expect(view).not_to include("clacky-kb-recall-cases")
    end

    it "styles the pane's buttons with the shared .kb-btn family" do
      expect(view).to include("kb-btn kb-btn-sm kb-btn-ghost", "kb-btn kb-btn-sm kb-btn-primary")
      expect(view).not_to include("kb-cases-link", "kb-cases-add", "kb-cases-run")
      expect(view).not_to include("border-radius: 999px; background: ${ACCENT}; color: #fff")
    end

    it "filters the test question list as you type" do
      script = File.expand_path("../support/knowledge_case_filter_test.js", __dir__)
      output, status = Open3.capture2e("node", script)
      expect(status.success?).to be(true), output

      expect(view).to include('class: "kb-cases-search"', 't("recall.cases.found"')
      expect(view).to include('search.addEventListener("input"')
      expect(view).to include("rows.map(([c, i]) => caseRow(c, i))")
      expect(view).not_to include("cases.map(caseRow)")
    end

    it "closes only the top-most dialog on Escape" do
      script = File.expand_path("../support/knowledge_escape_stack_test.js", __dir__)
      output, status = Open3.capture2e("node", script)
      expect(status.success?).to be(true), output

      expect(view).to include("const isTopDialog = (close) => dialogs[dialogs.length - 1] === close;",
                              'if (e.key === "Escape" && isTopDialog(close)) close();',
                              "if (ev.key !== \"Escape\" || !isTopDialog(close)) return;")
    end

    it "edits the questions in a sheet instead of importing or exporting a file" do
      expect(view).to include('overlaySheet("kb-modal-cases")', "kb-cases-list")
      expect(view).to include("kb-case-edit", "kb-case-del")
      expect(view).to include('t("recall.cases.manage")')
      expect(view).not_to include("recall.cases.import", "recall.cases.export")
      expect(view).not_to include("kb-import-file", "kb-modal-import")
    end

    it "defines every recall.cases string in both language blocks" do
      %w[recall.cases
         recall.cases.add
         recall.cases.empty
         recall.cases.empty.sub
         recall.cases.del
         recall.cases.added
         recall.cases.deleted
         recall.cases.run
         recall.cases.running
         recall.cases.manage
         recall.cases.confirmDel
         recall.cases.edit
         recall.cases.dupe
         recall.cases.full
         recall.edit.title
         recall.edit.new
         recall.edit.intro
         recall.edit.q
         recall.edit.q.ph
         recall.edit.expect
         recall.edit.expect.hint
         recall.edit.expect.none
         recall.edit.expect.search
         recall.edit.more
         recall.edit.must
         recall.edit.must.ph
         recall.edit.must.hint
         recall.edit.forbid
         recall.edit.forbid.ph
         recall.edit.forbid.hint
         recall.edit.save
         recall.report.title
         recall.report.at
         recall.report.recalled
         recall.report.recall
         recall.report.grade
         recall.report.answer
         recall.report.pass
         recall.report.miss
         recall.report.unchecked
         recall.report.unchecked.tip
         recall.report.nohit
         recall.report.missing
         recall.report.none
         recall.report.back
         recall.report.rerun
         recall.tab.search
         recall.tab.cases
         recall.cases.count
         recall.run.ready
         recall.run.ready.sub
         recall.answer.check
         recall.answer.running
         recall.answer.hint
         recall.answer.correct
         recall.answer.wrong
         recall.answer.error
         recall.answer.errorHint
         recall.answer.unchecked
         recall.answer.summary
         recall.answer.none
         recall.answer.reply
         recall.answer.missing
         recall.answer.violated].each do |key|
        count = view.scan(/\"#{Regexp.escape(key)}\":/).size
        expect(count).to eq(2), "expected #{key} in both en and zh, found #{count}"
      end
    end

    it "runs the saved questions as a batch and shows the report inside the same tab" do
      expect(view).to include('call("POST", "/cases/run"')
      expect(view).to include("kb-report-summary", "kb-report-row-", "kb-case-dot-")
      expect(view).to include('t("recall.report.recall")', 't("recall.report.grade")')
      # The report replaces the question list in place; it must not open a
      # second sheet on top of the panel it was launched from.
      expect(view).to include("kb-report-view")
      expect(view).not_to include('overlaySheet("kb-modal-report")')
      expect(view).not_to include("kb-modal-report")
      expect(view).to include('t("recall.report.back")')
    end

    it "spins the answer-check button while a batch is in flight" do
      # One model call per question means the counter can sit still long enough
      # to look frozen, so the icon has to move.
      expect(view).to include('answerRunning ? el("span", { class: "kb-spinner" }) : svg("target", null, 14)')
      expect(view).to include("setCheckBusy(true);")
      script = File.expand_path("../support/knowledge_answer_check_spinner_test.js", __dir__)
      output, status = Open3.capture2e("node", script)
      expect(status.success?).to be(true), output
    end

    it "filters the report down to the rows a failure counter points at" do
      # "70 correct, 4 wrong" is unreadable across 74 rows unless the failing
      # counters can narrow the list to those four.
      expect(view).to include('chip("bad", "wrong", bad, "wrong")')
      expect(view).to include('chip("fail", "error", failed, "error")')
      expect(view).to include('class: "kb-report-filter"')
      expect(view).to include('t("recall.answer.filtered"')
      # The green "all graded questions passed" line covers recall only and used
      # to sit directly above a red "4 wrong" counter.
      expect(view).to include("r.missed === 0 && r.passed > 0 && answerClean()")
      # Every row opens into its hits and reply, so it has to advertise that.
      expect(view).to include('el("span", { class: "kb-report-toggle" }, [svg("chevron", null, 14)])')
      expect(view).to include('line.classList.toggle("open", open)')
      script = File.expand_path("../support/knowledge_answer_filter_test.js", __dir__)
      output, status = Open3.capture2e("node", script)
      expect(status.success?).to be(true), output
    end

    it "colours a wrong verdict differently from a right one" do
      # The verdict variants used to be single-class rules declared above the
      # plain .kb-report-tag rule: same specificity, later rule wins, so the
      # grey default painted all three verdicts and the column said nothing.
      expect(view).not_to match(/^    \.kb-report-tag-(correct|wrong|error) \{/m)
      # The pill padding sits on the plain rule: a tinted verdict and a bare one
      # then end in the same column instead of drifting apart.
      expect(view).to include(".kb-report-tag { flex: none; margin-left: 8px; padding: 1px 7px; border-radius: 999px; font-size: 0.7rem; color: var(--color-text-tertiary); }")
      expect(view).to include(".kb-report-tag.kb-report-tag-correct { background: rgba(16, 185, 129, .13); color: var(--kb-ok); }")
      expect(view).to include(".kb-report-tag.kb-report-tag-error { background: rgba(245, 158, 11, .15); color: var(--kb-warn); }")
      # A wrong answer is the only thing anyone scans a 70-row report for, so it
      # also carries weight and a tinted pill instead of colour alone.
      wrong = view[/^    \.kb-report-tag\.kb-report-tag-wrong \{[^}]*\}/m]
      expect(wrong).to be_a(String)
      expect(wrong).to include("color: var(--color-error)", "font-weight: 600", "background: rgba(239, 68, 68, .12)")
    end

    it "adds and edits a question through the same full form, with a document picker" do
      # "+" must open the editor, not the one-line inline input it used to.
      expect(view).to include("onclick: () => openEditor(-1)")
      expect(view).not_to include("kb-case-input")
      expect(view).to include("kb-src-list", "kb-src-row", "kb-src-chip")
      expect(view).to include('call("GET", "/entries")')
      # Grading rules stay folded away behind a disclosure.
      expect(view).to include("kb-field-more")
      # The free-text "type" field is gone: it meant nothing to the user and
      # nothing read it.
      expect(view).not_to include('t("recall.edit.type")')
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

  describe "panel answer check UI" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "gives a failed model call its own counter instead of dropping it" do
      expect(view).to include('const cls = "kb-report-kv kb-report-kv-" + style')
      expect(view).to include('const failed = all.filter((c) => c.verdict === "error").length;')
      expect(view).to include("bad === 0 && !failed ?")
    end

    it "explains an empty reply rather than leaving the row with a bare tag" do
      expect(view).to include('text: t("recall.answer.errorHint")')
      expect(view).to include('"recall.answer.errorHint": "The model returned nothing this time.')
      expect(view).to include('"recall.answer.errorHint": "模型这次没有返回内容')
    end

    it "labels the answer counters apart from the recall ones" do
      expect(view).to include('el("span", { class: "kb-report-group-head", text: t("recall.report.answer") })')
    end

    it "still opens the answer block when the check failed and there is no reply" do
      expect(view).to include('check && check.verdict !== "unchecked" ? [answerBlock(check)] : []')
    end
  end

  describe "panel agent-tool settings UI" do
    let(:view) { File.read(File.join(KB_PANEL_EXT_DIR, "panels/kb/view.js")) }

    it "exposes a positive switch from the header actions, in both languages" do
      expect(view).to include('t("btn.settings")', 't("set.allTools")', 't("set.followUp")')
      expect(view).to include('"btn.settings": "Settings"', '"btn.settings": "设置"')
      expect(view).to include('"set.allTools": "Allow every tool"', '"set.allTools": "允许使用全部工具"')
      expect(view).to include('"set.followUp": "Suggest follow-up questions"', '"set.followUp": "推荐后续问题"')
    end

    it "defaults allow-all to on and follow-up suggestions to off" do
      expect(view).to include('settings.allow_all_tools !== false', 'settings.follow_up_questions === true')
    end

    it "keeps one description of what turning it off does, instead of rewording it per state" do
      expect(view).to include('t("set.allTools.desc")')
      expect(view).to include('"set.allTools.desc": "关闭后，该 Agent 只能检索和阅读这里的资料')
      expect(view).not_to include("set.allTools.on", "set.allTools.off")
      expect(view).to include('t("set.followUp.desc")')
      expect(view).to include('"set.followUp.desc": "开启后，每次基于知识库回答都会附带 2-3 个推荐后续问题。"')
    end

    it "reads and writes the setting through the API and says it lands on new sessions" do
      expect(view).to include('call("GET", "/settings")', 'call("POST", "/settings", { allow_all_tools: allowAll, follow_up_questions: followUp })')
      expect(view).to include('"set.saved": "已保存，新会话生效。"')
      expect(view).to include(".kb-switch.on { background: var(--color-accent-primary); }")
    end

    it "locks the follow-up switch and links to the extension page when the advisor extension is unavailable" do
      expect(view).to include("settings.follow_up_available !== false")
      expect(view).to include('"set.followUp.unavailable": "需先在扩展管理中安装并启用「工作建议」扩展，后续问题由它生成。"')
      expect(view).to include('"set.followUp.goExt": "去扩展管理"')
      expect(view).to include('location.hash = "#extensions/advisor"')
      expect(view).to include("switchButton(followUp, (v) => { followUp = v; }, !followUpAvailable)")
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
