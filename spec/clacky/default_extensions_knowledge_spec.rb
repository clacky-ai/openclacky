# frozen_string_literal: true

require "spec_helper"

KNOWLEDGE_EXT_DIR = File.expand_path("../../lib/clacky/default_extensions/knowledge", __dir__)
require File.join(KNOWLEDGE_EXT_DIR, "lib/knowledge")
require File.join(KNOWLEDGE_EXT_DIR, "tools/kb_search")
require File.join(KNOWLEDGE_EXT_DIR, "tools/kb_read")

RSpec.describe "Knowledge default extension" do
  let(:root) { Dir.mktmpdir }

  before do
    Clacky::Knowledge.root = root
    # Keep extension data (agent_settings.yml) inside the temp dir so loading
    # the hook file never touches the real ~/.clacky/ext-data.
    stub_const("Clacky::ExtensionLoader::DATA_DIR", File.join(root, "ext-data"))
  end
  after do
    Clacky::Knowledge.root = nil
    FileUtils.remove_entry(root) if Dir.exist?(root)
  end

  def write_kb(enabled: true, extra: "")
    File.write(File.join(root, "kb.yml"), "version: 1\nenabled: #{enabled}\n#{extra}")
  end

  def write_entry(rel, body, meta = nil)
    path = File.join(root, "entries", rel)
    FileUtils.mkdir_p(File.dirname(path))
    front = meta ? "---\n#{meta.map { |k, v| "#{k}: #{v}" }.join("\n")}\n---\n" : ""
    File.write(path, front + body)
  end

  describe "manifest" do
    let(:state_file) { File.join(Dir.mktmpdir, "state.json") }

    before { stub_const("Clacky::ExtensionLoader::STATE_FILE", state_file) }
    after  { FileUtils.remove_entry(File.dirname(state_file)) }

    def load_builtin(tmp)
      Clacky::ExtensionLoader.load_all(
        layers: { builtin: File.dirname(KNOWLEDGE_EXT_DIR), installed: tmp, local: tmp }, force: true
      )
    end

    it "is off by default: contributes nothing until the user turns it on" do
      tmp = Dir.mktmpdir
      result = load_builtin(tmp)
      expect(result.errors).to be_empty
      expect(result.containers).to have_key("knowledge")
      expect(Clacky::ExtensionLoader.disabled?("knowledge")).to be true
      expect(result.hooks.select { |h| h.ext_id == "knowledge" }).to be_empty
      expect(result.tools.select { |t| t.ext_id == "knowledge" }).to be_empty
      expect(result.agents.map(&:id)).not_to include("knowledge")
    ensure
      FileUtils.remove_entry(tmp)
    end

    it "once enabled, adds a standalone knowledge agent whitelisted to the kb tools, with the hook and tools scoped to it" do
      tmp = Dir.mktmpdir
      Clacky::ExtensionLoader.enable!("knowledge")
      result = load_builtin(tmp)
      expect(result.errors).to be_empty
      hooks = result.hooks.select { |h| h.ext_id == "knowledge" }
      expect(hooks.map { |h| h.spec["event"] }).to eq(["on_start"])
      tools = result.tools.select { |t| t.ext_id == "knowledge" }
      expect(tools.map(&:id)).to contain_exactly("kb_search", "kb_read")
      expect(tools.map { |t| t.spec["attach"] }).to all(eq(["knowledge"]))
      agent = result.agents.find { |a| a.id == "knowledge" }
      expect(agent.spec).to include("title_zh" => "知识库")
      # Unrestricted by default: the owner can narrow it from the Knowledge
      # Base page (stored in ext-data, not here).
      expect(agent.spec["tools_allow"]).to be_nil
      # Not built on general: no "versatile digital employee" prompt and no
      # tools attached to general (e.g. meeting) leak in.
      expect(agent.spec["base_agent"]).to be_nil
      expect(agent.spec["hidden"]).to be_falsey
      prompt = File.read(agent.spec["prompt_abs"])
      expect(prompt).to include("[K1]", "kb_search")
      expect(prompt).not_to include("handled as usual")
      # The scope rules are gated: dropping them (switch on = every tool) must
      # also drop the refusal, otherwise the agent still turns work away.
      expect(prompt).to include("{{#if tools_restricted}}", "{{#if !tools_restricted}}")
      expect(prompt.index("{{#if tools_restricted}}")).to be < prompt.index("only answer questions about the knowledge base")
      # Off-topic requests get one fixed sentence: no general-knowledge
      # fallback, no alternative suggestions, no commands.
      expect(prompt).to include("这个问题和知识库无关，我无法回答", "This question is outside the knowledge base")
      expect(prompt.index("{{#if tools_restricted}}")).to be < prompt.index("这个问题和知识库无关，我无法回答")
      expect(prompt).not_to include("answer from general knowledge only if helpful", "suggest what you can help with instead")
      # Follow-up suggestions are gated by the owner setting and only then
      # grant ask_user; refusals and empty answers must not ask.
      expect(prompt).to include("{{#if follow_up_questions}}", "Follow-up questions:", "ask_user", "2-3", "Do not call", "tools_restricted")
      expect(prompt.index("{{#if follow_up_questions}}")).to be < prompt.index("Follow-up questions:")
      expect(prompt.index("Follow-up questions:")).to be < prompt.index("{{#if tools_restricted}}")
      # The follow-up rule must apply to every grounded reply, and the shared
      # prompt stays domain-neutral (no example-specific nouns).
      expect(prompt).to include("short answers included", "earlier turn")
      expect(prompt).not_to include("器物")
      panel = result.panels.find { |p| p.ext_id == "knowledge" }
      expect(panel.id).to eq("kb")
      expect(Array(panel.spec["attach"])).to be_empty
      expect(result.api.map(&:ext_id)).to include("knowledge")
      view = File.read(File.join(KNOWLEDGE_EXT_DIR, "panels/kb/view.js"))
      expect(view).to include('mount("sidebar.nav.bottom"', "order: 110", 'registerWorkspace(WS_ID')
    ensure
      FileUtils.remove_entry(tmp)
    end
  end

  describe "follow-up question setting" do
    it "is off by default and only grants ask_user when enabled" do
      expect(Clacky::Knowledge.follow_up_questions?).to be false
      expect(Clacky::Knowledge::RESTRICTED_TOOLS).to eq(%w[kb_search kb_read])
      expect(Clacky::Knowledge.restricted_tools).to eq(%w[kb_search kb_read])
      expect(Clacky::Knowledge.restricted_tools(follow_up: true)).to eq(%w[kb_search kb_read ask_user])
    end

    it "saves both switches and keeps ask_user out of the whitelist while off" do
      Clacky::Knowledge.save_settings(allow_all: false, follow_up_questions: false)
      expect(Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]["knowledge"]).to eq(
        "tools_allow" => %w[kb_search kb_read]
      )

      Clacky::Knowledge.save_settings(allow_all: false, follow_up_questions: true)
      entry = Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]["knowledge"]
      expect(entry["tools_allow"]).to eq(%w[kb_search kb_read ask_user])
      expect(entry["follow_up_questions"]).to be true
      expect(Clacky::Knowledge.follow_up_questions?).to be true

      Clacky::Knowledge.save_settings(allow_all: true, follow_up_questions: true)
      entry = Clacky::ExtensionLoader.agent_settings("knowledge")["agents"]["knowledge"]
      expect(entry).to eq("follow_up_questions" => true)
    end

    it "deletes the settings file when both switches are back to defaults" do
      Clacky::Knowledge.save_settings(allow_all: false, follow_up_questions: true)
      Clacky::Knowledge.save_settings(allow_all: true, follow_up_questions: false)
      expect(Clacky::ExtensionLoader.agent_settings("knowledge")).to eq({})
      expect(File).not_to exist(Clacky::ExtensionLoader.agent_settings_path("knowledge"))
    end

    it "keeps unrelated owner settings" do
      Clacky::ExtensionLoader.save_agent_settings(
        "knowledge",
        "agents" => {
          "knowledge" => { "tools_allow" => %w[kb_search kb_read], "custom" => "x" },
          "other" => { "tools_allow" => ["kb_search"] }
        },
        "theme" => "dark"
      )
      Clacky::Knowledge.save_settings(allow_all: false, follow_up_questions: true)
      settings = Clacky::ExtensionLoader.agent_settings("knowledge")
      expect(settings["theme"]).to eq("dark")
      expect(settings["agents"]["other"]).to eq("tools_allow" => ["kb_search"])
      expect(settings["agents"]["knowledge"]).to include("custom" => "x", "follow_up_questions" => true)
      expect(settings["agents"]["knowledge"]["tools_allow"]).to eq(%w[kb_search kb_read ask_user])
    end

    it "injects the follow-up prompt only when the setting is on" do
      prompt_abs = File.join(KNOWLEDGE_EXT_DIR, "agents/knowledge/system_prompt.md")
      unit = Clacky::ExtensionLoader::Unit.new(
        kind: :agent, id: "knowledge", ext_id: "knowledge", layer: :builtin, origin: "builtin",
        dir: KNOWLEDGE_EXT_DIR,
        spec: { "prompt" => "agents/knowledge/system_prompt.md", "prompt_abs" => prompt_abs, "tools" => [] }
      )
      allow(Clacky::ExtensionLoader).to receive(:last_result)
        .and_return(double("result", agents: [unit]))

      expect(Clacky::AgentProfile.load("knowledge").system_prompt).not_to include("Follow-up questions:")
      Clacky::Knowledge.save_settings(allow_all: true, follow_up_questions: true)
      expect(Clacky::AgentProfile.load("knowledge").system_prompt).to include("Follow-up questions:")
    end
  end

  describe "panel view" do
    it "hints icon-only row buttons, but leaves the modal close button to its aria-label" do
      view = File.read(File.join(KNOWLEDGE_EXT_DIR, "panels/kb/view.js")).lines
      row = view.find { |l| l.include?('"kb-row-act"') }
      expect(row).to include("data-tooltip")
      expect(row).not_to include("title:")
      close = view.find { |l| l.include?('"modal-close-btn"') }
      expect(close).to include('"aria-label"')
      expect(close).not_to include("data-tooltip")
      expect(close).not_to include("title:")
      expect(view.join).to include('"close": "关闭"')
    end

    it "explains the recall score number on hover, in both languages" do
      view = File.read(File.join(KNOWLEDGE_EXT_DIR, "panels/kb/view.js"))
      expect(view).to include('"data-tooltip": t("recall.score.tip"')
      expect(view).to include('"recall.score.tip": "相关度 {{score}}\\n')
      expect(view).to include('"recall.score.tip": "Relevance {{score}}\\n')
    end

    it "keeps recent recall-test queries and can clear them, labelled in both languages" do
      view = File.read(File.join(KNOWLEDGE_EXT_DIR, "panels/kb/view.js"))
      expect(view).to include('"recall.history": "Recent searches"', '"recall.history.clear": "Clear"')
      expect(view).to include('"recall.history": "搜索历史"', '"recall.history.clear": "清空"')
      expect(view).to include('const HISTORY_KEY = "clacky-kb-recall-history"')
      expect(view).to include("rememberQuery(query)") # recorded on every search
      expect(view).to include("loadHistory().filter((old) => old !== v)") # newest first, de-duplicated
      expect(view).to include("saveHistory([])") # the Clear action
    end

    it "expands a hit into its matched passage, with the whole document one click away" do
      view = File.read(File.join(KNOWLEDGE_EXT_DIR, "panels/kb/view.js"))
      # Expanding swaps in the passage the search already returned: no entry
      # fetch, so a card can never open the entire document instead of the hit.
      expect(view).to include("const passage = h.snippet || h.excerpt;")
      expect(view).to include("hitText.textContent = expanded ? passage : excerpt;")
      # Nothing in the hit list may call the API: expanding is pure display.
      expect(view[/function drawHits.*?\n  \}\n/m]).to be_a(String).and(satisfy { |fn| !fn.include?("call(") })
      expect(view).to include('card.classList.toggle("expanded", expanded)')
      expect(view).to include(".kb-hit.expanded .kb-hit-text")
      # The document itself is a separate destination in the card head, so the
      # two actions cannot be confused.
      expect(view).to include('actBtn("file", t("recall.open"), () => openEntry(h.path))')
      expect(view).to include('"recall.open": "View document"', '"recall.open": "查看原文"')
      # a chevron in the head, flipped when open, so the card reads as expandable
      expect(view).to include('class: "kb-hit-toggle"')
      expect(view).to include(".kb-hit.expanded .kb-hit-toggle { transform: rotate(180deg); }")
    end

    it "styles the recall history trigger with the accent hover and hides the native clear button" do
      view = File.read(File.join(KNOWLEDGE_EXT_DIR, "panels/kb/view.js"))
      expect(view).to include(".kb-recall-hist-btn:hover { background: color-mix(in srgb, var(--color-accent-primary) 8%, transparent)")
      expect(view).to include(".kb-recall-input::-webkit-search-cancel-button")
    end

    it "offers name / last-updated sorting, labelled in both languages and remembered" do
      view = File.read(File.join(KNOWLEDGE_EXT_DIR, "panels/kb/view.js"))
      expect(view).to include('"sort.name": "Default"', '"sort.time": "Last updated"')
      expect(view).to include('"sort.name": "默认"', '"sort.time": "更新时间"')
      expect(view).to include("newFolder, sortButton()")
      # Newest first for both groups; the choice survives a reload.
      expect(view).to include('state.sort === "time"')
      expect(view).to include('const SORT_KEY = "clacky-kb-sort"')
      expect(view).to include("localStorage.setItem(SORT_KEY, v)")
    end
  end

  describe "tokenizer" do
    it "splits Chinese into bigrams and Latin into lower-cased words" do
      expect(Clacky::Knowledge::Index.tokenize("振成楼 Hakka 1912")).to eq(%w[振成 成楼 hakka 1912])
      expect(Clacky::Knowledge::Index.tokenize("楼")).to eq(["楼"])
    end

    it "folds traditional characters, so a simplified query tokenizes like the traditional text" do
      expect(Clacky::Knowledge::Index.tokenize("客家語言的特徵"))
        .to eq(Clacky::Knowledge::Index.tokenize("客家语言的特征"))
      expect(Clacky::Knowledge::Index.tokenize("土客械鬥")).to eq(%w[土客 客械 械斗])
    end

    it "folds the variant spellings Hakka sources use for She and Yao" do
      expect(Clacky::Knowledge::Index.tokenize("畬族"))
        .to eq(Clacky::Knowledge::Index.tokenize("畲族"))
      expect(Clacky::Knowledge::Index.tokenize("猺民"))
        .to eq(Clacky::Knowledge::Index.tokenize("瑶民"))
    end
  end

  describe "query terms" do
    let(:index) { Clacky::Knowledge::Index }

    it "keeps the whole query as one phrase, splitting nothing off" do
      expect(index.query_terms("振成楼在哪里？")).to eq(["振成楼在哪里？"])
      expect(index.query_terms("振成楼 Hakka 1912")).to eq(["振成楼 hakka 1912"])
      expect(index.query_terms("振成楼的建造，时间")).to eq(["振成楼的建造，时间"])
      expect(index.query_terms("客家山歌")).to eq(["客家山歌"])
    end

    it "trims surrounding whitespace and returns nothing for a blank query" do
      expect(index.query_terms("  振成楼  ")).to eq(["振成楼"])
      expect(index.query_terms("   ")).to eq([])
      expect(index.query_terms(nil)).to eq([])
    end

    it "folds traditional characters, so a simplified query matches like the traditional text" do
      expect(index.query_terms("客家語言")).to eq(index.query_terms("客家语言"))
      expect(index.query_terms("土客械鬥")).to eq(["土客械斗"])
    end

    it "folds the variant spellings Hakka sources use for She and Yao" do
      expect(index.query_terms("畬族")).to eq(index.query_terms("畲族"))
      expect(index.query_terms("猺民")).to eq(index.query_terms("瑶民"))
    end
  end

  describe "traditional-to-simplified table" do
    let(:t2s) { Clacky::Knowledge::T2S }

    it "keeps the source and target strings aligned, as String#tr requires" do
      expect(t2s.from.length).to eq(t2s.to.length)
      expect(t2s.pairs.size).to be > 3000
    end

    it "holds no ASCII metacharacters that #tr would read as a range or negation" do
      expect(t2s.from).not_to match(/[A-Za-z0-9^\\-]/)
    end

    # A canary, not a proof of completeness: the table is a snapshot of
    # OpenCC, and picking up a new traditional source is what this catches.
    it "covers the characters traditional sources actually use" do
      sample = "語韻鬥國學會兒臺灣華僑鄉鎮縣誌記錄體點為與這個們來時說對後從經產義處當發開關實現東廣"
      unchanged = sample.chars.uniq.select { |c| t2s.convert(c) == c }
      expect(unchanged).to be_empty
    end
  end

  describe "enabled switch" do
    it "turns on once entries/ has a .md file, with no kb.yml" do
      expect(Clacky::Knowledge.enabled?).to be false
      write_entry("a.md", "正文")
      expect(File.exist?(File.join(root, "kb.yml"))).to be false
      expect(Clacky::Knowledge.enabled?).to be true
    end

    it "stays off when kb.yml says enabled: false" do
      write_entry("a.md", "正文")
      write_kb(enabled: false)
      expect(Clacky::Knowledge.enabled?).to be false
    end

    it "creates entries/ when the hook file loads" do
      allow(Clacky::ExtensionHookRegistry).to receive(:add)
      load File.join(KNOWLEDGE_EXT_DIR, "hooks/kb_inject.rb")
      expect(Dir.exist?(File.join(root, "entries"))).to be true
    end
  end

  describe "store" do
    it "reads frontmatter and falls back to the relative path" do
      write_entry("点位/门楼.md", "门楼正文", id: "menlou", title: "振成楼门楼", category: "点位", source: "《楼志》p12")
      write_entry("人物/林鸿超.md", "生平")
      entries = Clacky::Knowledge.store.entries.sort_by(&:id)

      expect(entries.map(&:id)).to eq(%w[menlou 人物/林鸿超])
      expect(entries.first).to have_attributes(title: "振成楼门楼", folder: "点位", source: "《楼志》p12", body: "门楼正文")
      expect(entries.first).not_to respond_to(:category)
      expect(entries.last.title).to eq("林鸿超")
    end
  end

  describe "search" do
    before do
      write_kb
      write_entry("a.md", "振成楼建于1912年，是一座八卦形土楼。", title: "振成楼概况")
      write_entry("b.md", "承启楼是圆形土楼，被称为土楼之王。", title: "承启楼")
      write_entry("c.md", "客家擂茶的做法。", title: "擂茶")
    end

    it "ranks the relevant entry first and drops unrelated ones" do
      hits = Clacky::Knowledge.index.search("振成楼是哪一年建的", limit: 5)
      expect(hits.first.entry.title).to eq("振成楼概况")
      expect(hits.map { |h| h.entry.title }).not_to include("擂茶")
    end

    it "rebuilds the index when an entry changes" do
      expect(Clacky::Knowledge.index.search("福裕楼")).to be_empty
      write_entry("d.md", "福裕楼是府第式土楼。", title: "福裕楼")
      expect(Clacky::Knowledge.index.search("福裕楼").first.entry.title).to eq("福裕楼")
    end

    it "returns a traditional entry for a simplified query" do
      write_entry("trad.md", "客家語言的特徵：保留中古音韻，土客械鬥頻繁。", title: "客家研究導論")
      hits = Clacky::Knowledge.index.search("客家语言")
      expect(hits.first.entry.title).to eq("客家研究導論")

      hits = Clacky::Knowledge.index.search("土客械斗")
      expect(hits.first.entry.title).to eq("客家研究導論")
    end

    it "only counts a hit that carries the question's own terms" do
      hits = Clacky::Knowledge.index.search("振成楼是哪一年建的", limit: 5)
      expect(Clacky::Knowledge.grounding_hits("振成楼是哪一年建的", hits)).not_to be_empty

      # "什么人" only shares the bigram "什么" with an unrelated paragraph: the
      # snippet is still injected, but it never counts as grounding material.
      write_entry("d.md", "这里写的是什么话都不重要。", title: "杂记")
      weak = Clacky::Knowledge.index.search("林鸿超是什么人")
      expect(weak).not_to be_empty
      expect(Clacky::Knowledge.grounding_hits("林鸿超是什么人", weak)).to be_empty

      single = Clacky::Knowledge.index.search("擂茶")
      expect(Clacky::Knowledge.grounding_hits("擂茶", single).size).to eq(1)
    end

    it "matches the panel filter's phrase as one continuous run of characters" do
      write_entry("d.md", "这里只写到振成，后面没有了。", title: "残句")
      hits = Clacky::Knowledge.index.search_phrase("振成楼", limit: 5)
      expect(hits.map { |h| h.entry.title }).to eq(["振成楼概况"])

      expect(Clacky::Knowledge.index.search_phrase("客家擂茶").map { |h| h.entry.title }).to eq(["擂茶"])
      expect(Clacky::Knowledge.index.search_phrase("振成楼在哪里")).to be_empty
      expect(Clacky::Knowledge.index.search_phrase("在哪里")).to be_empty
    end

    it "ranks an entry that repeats the phrase above one that merely holds it" do
      write_entry("d.md", "振成楼的门楼很高。振成楼的墙很厚。振成楼有百年历史。", title: "门楼")
      hits = Clacky::Knowledge.index.search_phrase("振成楼", limit: 5)
      expect(hits.map { |h| h.entry.title }).to eq(["门楼", "振成楼概况"])
    end
  end

  describe "per-entry quota" do
    before do
      write_kb
      # Two chunks in one document: the paragraph holding the answer scores
      # lower on the query terms than the opening one.
      write_entry("a.md", ("振成楼建于1912年，是八卦形土楼。" * 20) + "\n\n" + ("振成楼的设计者是林鸿超。" * 15),
                  title: "振成楼概况")
      write_entry("b.md", "承启楼是圆形土楼，被称为土楼之王。", title: "承启楼")
    end

    it "keeps one chunk per document by default" do
      hits = Clacky::Knowledge.index.search("振成楼")
      expect(hits.count { |h| h.entry.title == "振成楼概况" }).to eq(1)
    end

    it "lets a second chunk of the same document compete" do
      hits = Clacky::Knowledge.index.search("振成楼", per_entry: 2, ratio: 0.0)
      expect(hits.count { |h| h.entry.title == "振成楼概况" }).to eq(2)
      expect(hits.map(&:text).join).to include("林鸿超")
    end

    it "drops a second chunk that scores below the ratio" do
      loose = Clacky::Knowledge.index.search("振成楼", per_entry: 2, ratio: 0.0)
      strict = Clacky::Knowledge.index.search("振成楼", per_entry: 2, ratio: 1.0)
      expect(strict.size).to be < loose.size
    end

    it "counts the limit in chunks, not documents" do
      hits = Clacky::Knowledge.index.search("振成楼", limit: 1, per_entry: 2, ratio: 0.0)
      expect(hits.size).to eq(1)
    end
  end

  describe "oversize paragraphs" do
    it "splits a paragraph with no blank lines into more than one chunk" do
      write_kb
      write_entry("a.md", "振成楼建于民国元年，楼内按八卦布局。" * 40, title: "长文")
      chunks = Clacky::Knowledge.index.instance_variable_get(:@chunks)
      expect(chunks.size).to be > 1
      expect(chunks.map { |c| c.text.length }.max).to be <= Clacky::Knowledge::Index::CHUNK_CHARS
    end

    it "keeps every character of the body" do
      write_kb
      body = "振成楼建于民国元年，楼内按八卦布局。" * 40
      write_entry("a.md", body, title: "长文")
      chunks = Clacky::Knowledge.index.instance_variable_get(:@chunks)
      joined = chunks.map { |c| c.text.gsub(/\s+/, "") }.join
      expect(joined).to include(body[0, 40].gsub(/\s+/, ""))
      expect(joined.length).to be >= body.gsub(/\s+/, "").length
    end

    it "measures the paragraph separator against the chunk cap when merging" do
      write_kb
      # 200 + 200 passes a check that ignores the two-character separator and
      # merges into 402 characters, so the snippet then cuts the merged tail.
      para = "振成楼按八卦布局" * 25
      expect(para.length).to eq(200)
      write_entry("a.md", "#{para}\n\n#{para}", title: "长文")
      chunks = Clacky::Knowledge.index.instance_variable_get(:@chunks)
      expect(chunks.map { |c| c.text.length }.max).to be <= Clacky::Knowledge::Index::CHUNK_CHARS
    end
  end

  describe "tuning config" do
    before { write_kb }

    it "falls back to the defaults when a value is missing" do
      expect(Clacky::Knowledge.top_k({})).to eq(18)
      expect(Clacky::Knowledge.per_entry({})).to eq(2)
      expect(Clacky::Knowledge.ratio({})).to eq(0.7)
    end

    it "clamps values that would break the retriever" do
      expect(Clacky::Knowledge.per_entry("inject_per_entry" => 0)).to eq(1)
      expect(Clacky::Knowledge.per_entry("inject_per_entry" => -3)).to eq(1)
      expect(Clacky::Knowledge.ratio("inject_ratio" => 1.5)).to eq(1.0)
      expect(Clacky::Knowledge.ratio("inject_ratio" => -1)).to eq(0.0)
    end

    it "reads the values from kb.yml" do
      write_kb(extra: "inject_top_k: 12\ninject_per_entry: 1\ninject_ratio: 0.5\n")
      expect(Clacky::Knowledge.top_k).to eq(12)
      expect(Clacky::Knowledge.per_entry).to eq(1)
      expect(Clacky::Knowledge.ratio).to eq(0.5)
    end
  end

  describe "incremental rebuild" do
    before do
      write_kb
      write_entry("a.md", "振成楼于1912年动工。", title: "振成楼")
      write_entry("b.md", "承启楼是圆形土楼。", title: "承启楼")
      Clacky::Knowledge.index
    end

    it "hands back the same index while nothing changed" do
      expect(Clacky::Knowledge.index).to equal(Clacky::Knowledge.index)
    end

    it "reads the new body after an edit of the same length" do
      path = File.join(root, "entries", "a.md")
      File.write(path, File.read(path).sub("1912", "1915"))
      FileUtils.touch(path, mtime: Time.now + 3)

      hits = Clacky::Knowledge.index.search("动工")
      expect(hits.map(&:text).join).to include("1915")
      expect(hits.map(&:text).join).not_to include("1912")
    end

    it "drops a deleted document" do
      File.delete(File.join(root, "entries", "b.md"))
      titles = Clacky::Knowledge.index.search("土楼").map { |h| h.entry.title }
      expect(titles).not_to include("承启楼")
    end

    it "picks up a document added after the first build" do
      write_entry("c.md", "环兴楼是另一座土楼。", title: "环兴楼")
      expect(Clacky::Knowledge.index.search("环兴楼").map { |h| h.entry.title }).to include("环兴楼")
    end

    it "does not reuse chunks across different roots" do
      first = Clacky::Knowledge.index
      other = Dir.mktmpdir
      begin
        Clacky::Knowledge.root = other
        write_kb
        write_entry("z.md", "环兴楼是另一座土楼。", title: "环兴楼")
        titles = Clacky::Knowledge.index.search("振成楼").map { |h| h.entry.title }
        expect(titles).not_to include("振成楼")
      ensure
        Clacky::Knowledge.root = root
        FileUtils.remove_entry(other)
      end
      expect(first.size).to eq(2)
    end

    it "produces the same chunks as a cold build" do
      entries = Clacky::Knowledge.store.entries
      cold = Clacky::Knowledge::Index.new(entries)
      warm = Clacky::Knowledge::Index.new(entries, reuse: cold)

      strip = lambda do |index|
        index.instance_variable_get(:@chunks).map { |c| [c.entry.path, c.text, c.hay, c.length] }
      end
      expect(strip.call(warm)).to eq(strip.call(cold))
      expect(warm.instance_variable_get(:@avg_len)).to eq(cold.instance_variable_get(:@avg_len))
    end
  end

  describe "snippet window" do
    let(:filler) { "土楼营造技艺与客家民俗。" * 40 }
    let(:answer) { "四水归堂指的是天井四面屋顶向内倾斜，雨水汇入天井。" }

    it "keeps the head when the matched term is already inside the window" do
      expect(Clacky::Knowledge.snippet("#{answer}#{filler}", "四水归堂")).to start_with("四水归堂")
    end

    it "slides the window onto a match that would otherwise be cut off" do
      out = Clacky::Knowledge.snippet("#{filler}#{answer}", "四水归堂是什么意思？")
      expect(out).to include("天井")
      expect(out).to start_with("…")
      expect(out.length).to be <= Clacky::Knowledge::SNIPPET_CHARS + 2
    end

    it "keeps the head when there is no question" do
      out = Clacky::Knowledge.snippet("#{filler}#{answer}")
      expect(out).to start_with("土楼营造技艺")
      expect(out).not_to include("天井")
    end

    it "finds the term across traditional and simplified forms" do
      trad = "#{filler}四水歸堂指的是天井四面屋頂向內傾斜。"
      expect(Clacky::Knowledge.snippet(trad, "四水归堂")).to include("天井")
    end

    it "gives the panel a short excerpt centred on the match while recall keeps the whole chunk" do
      chunk = "#{"土楼营造技艺与客家民俗。" * 28}#{answer}"
      expect(chunk.length).to be <= Clacky::Knowledge::SNIPPET_CHARS
      expect(Clacky::Knowledge.snippet(chunk, "四水归堂")).to eq(chunk)

      out = Clacky::Knowledge.excerpt(chunk, ["四水归堂"])
      expect(out.length).to be <= Clacky::Knowledge::EXCERPT_CHARS + 2
      expect(out.index("四水归堂")).to be <= Clacky::Knowledge::EXCERPT_LEAD + 1
    end
  end

  # Extracted PDF / Word text arrives without paragraph breaks; the index splits
  # on blank lines, so such a document ends up as one chunk and the model only
  # ever sees its first 400 characters.
  describe "paragraph reflow" do
    let(:norm) { Clacky::Knowledge::Normalizer }

    it "cuts one unbroken line into paragraphs no longer than a chunk" do
      body = "振成楼建于民国元年。" + ("楼内共有两百余间房，按八卦布局排列。" * 60)
      out = norm.reflow(body)

      expect(out.split(/\n\s*\n/).size).to be > 1
      expect(out.split(/\n\s*\n/).map(&:length).max).to be <= Clacky::Knowledge::Normalizer::CHUNK
      expect(norm.squeeze(out)).to eq(norm.squeeze(body))
    end

    it "joins lines broken in the middle of a sentence" do
      body = "客家土楼以夯土筑墙，\n墙厚一米有余，\n冬暖夏凉。"
      expect(norm.reflow(body)).to eq("客家土楼以夯土筑墙，墙厚一米有余，冬暖夏凉。")
    end

    it "starts a new paragraph after a full stop" do
      expect(norm.reflow("第一句。\n第二句。")).to eq("第一句。\n\n第二句。")
    end

    it "starts a new paragraph at a heading that carries no Markdown marker" do
      expect(norm.reflow("上文。\n第二章 土楼的营造\n正文。")).to eq("上文。\n\n第二章 土楼的营造\n\n正文。")
    end

    it "leaves Markdown blocks and table rows on their own lines" do
      body = "| 楼名 | 年代 |\n| 振成楼 | 1912 |\n## 结构\n正文。"
      expect(norm.reflow(body)).to eq("| 楼名 | 年代 |\n| 振成楼 | 1912 |\n\n## 结构\n\n正文。")
    end

    it "inserts a space when joining wrapped English lines" do
      expect(norm.reflow("the wall is\none metre thick")).to eq("the wall is one metre thick")
    end

    it "does not change a document that is already formatted" do
      body = "第一段。\n\n第二段。"
      expect(norm.reflow(body)).to eq(body)
    end

    it "is idempotent" do
      once = norm.reflow("第一句。\n第二句。\n#{'内容' * 400}。")
      expect(norm.reflow(once)).to eq(once)
    end
  end

  describe "on_start hook" do
    let(:hook) do
      captured = nil
      allow(Clacky::ExtensionHookRegistry).to receive(:add) { |*_, &blk| captured = blk }
      load File.join(KNOWLEDGE_EXT_DIR, "hooks/kb_inject.rb")
      captured
    end
    let(:history) { Clacky::MessageHistory.new }
    let(:agent) do
      double("agent", history: history, agent_profile: double(name: "knowledge")).tap do |a|
        allow(a).to receive(:instance_variable_get).with(:@is_subagent).and_return(false)
      end
    end

    before { write_entry("a.md", "振成楼建于1912年。", title: "振成楼概况", source: "《楼志》") }

    it "injects cited passages without any kb.yml" do
      hook.call("振成楼", agent, { run_id: "3" })

      msg = history.to_a.last
      expect(msg).to include(role: "user", system_injected: true, task_id: 3)
      expect(msg[:content]).to include("[K1] 振成楼概况", "source: 《楼志》", "<knowledge_base>")
    end

    it "logs a channel question without the agent-only sender prefix" do
      hook.call("[Sender: ou_9228caab]\n振成楼什么时候建的", agent, {})

      rows = Dir[File.join(root, "stats", "*.jsonl")].flat_map { |f| File.readlines(f) }.map { |l| JSON.parse(l) }
      expect(rows.first[Clacky::Knowledge::Stats::Q]).to eq("振成楼什么时候建的")
    end

    it "cites the folder an entry lives in" do
      write_entry("青岚茶志/第一章/起源.md", "青岚茶起源于清代。", title: "起源")
      hook.call("青岚茶起源", agent, {})
      expect(history.to_a.last[:content]).to include("[K1] 起源 · folder: 青岚茶志/第一章 (id: 青岚茶志/第一章/起源)")
    end

    it "still injects a weak match but logs it as a gap" do
      write_entry("d.md", "这里写的是什么话都不重要。", title: "杂记")
      hook.call("林鸿超是什么人", agent, {})

      expect(history.to_a.last[:content]).to include("杂记")
      rows = Dir[File.join(root, "stats", "*.jsonl")].flat_map { |f| File.readlines(f) }.map { |l| JSON.parse(l) }
      expect(rows.size).to eq(1)
      expect(rows.first[Clacky::Knowledge::Stats::N]).to eq(0)
      expect(Clacky::Knowledge.stats.report(days: "all")[:kpi][:gaps]).to eq(1)
    end

    it "does nothing when disabled, unmatched, or for subagents" do
      write_kb(enabled: false)
      hook.call("振成楼", agent, {})
      write_kb
      hook.call("擂茶", agent, {})
      allow(agent).to receive(:instance_variable_get).with(:@is_subagent).and_return(true)
      hook.call("振成楼", agent, {})

      expect(history.to_a).to be_empty
    end

    it "skips every agent other than knowledge" do
      %w[general coding secretary].each do |name|
        other = double("agent", history: history, agent_profile: double(name: name))
        allow(other).to receive(:instance_variable_get).with(:@is_subagent).and_return(false)
        hook.call("振成楼", other, {})
      end

      expect(history.to_a).to be_empty
    end

    it "never raises into the turn" do
      write_kb
      allow(Clacky::Knowledge).to receive(:index).and_raise("boom")
      expect { hook.call("振成楼", agent, {}) }.not_to raise_error
    end
  end

  describe "tools" do
    before do
      write_kb
      write_entry("a.md", "第一行\n振成楼建于1912年\n第三行\n第四行", id: "zcl", title: "振成楼概况")
    end

    it "kb_search returns cited hits" do
      result = Clacky::Tools::KbSearch.new.execute(query: "振成楼")
      expect(result[:count]).to eq(1)
      expect(result[:results]).to include("[K1] 振成楼概况", "(id: zcl)")
    end

    it "kb_search keeps two passages of one document, like the injected context" do
      # Each paragraph alone fills more than half a chunk, so the body yields
      # two chunks of the same document.
      para = "振成楼按八卦布局内通廊式。" * 16
      write_entry("b.md", "#{para}\n\n#{para}", { id: "bgl", title: "振成楼布局" })

      result = Clacky::Tools::KbSearch.new.execute(query: "振成楼布局")

      expect(result[:results].scan(/\[K\d\] 振成楼布局/).size).to eq(2)
    end

    it "kb_read returns the full body or greps within it" do
      tool = Clacky::Tools::KbRead.new
      expect(tool.execute(id: "zcl")[:content]).to include("第四行")

      grep = tool.execute(id: "zcl", pattern: "1912", context: 1)
      expect(grep[:matches]).to eq(1)
      expect(grep[:content]).to eq("1: 第一行\n2: 振成楼建于1912年\n3: 第三行")
      expect(tool.execute(id: "nope")[:error]).to include("No entry")
    end

    it "reports not enabled instead of searching" do
      write_kb(enabled: false)
      expect(Clacky::Tools::KbSearch.new.execute(query: "振成楼")[:error]).to include("empty or turned off")
    end
  end
end
