# frozen_string_literal: true

require "webrick"

# The parser scripts run as standalone subprocesses, so the top-level methods
# are loaded directly rather than required as a library. The `__FILE__ ==
# $PROGRAM_NAME` guard keeps `main` from running on load.
load File.expand_path("../../../lib/clacky/default_parsers/deepseek_ocr.rb", __dir__)

RSpec.describe "deepseek_ocr.rb page handling" do
  def page(index, text, finish_reason = "stop")
    { "index" => index, "text" => text, "finish_reason" => finish_reason }
  end

  def payload(*pages)
    { "page_count" => pages.size, "pages" => pages }
  end

  describe "#page_texts" do
    it "numbers pages from 1" do
      result = page_texts(payload(page(0, "第一頁"), page(1, "第二頁")))

      expect(result).to eq(["--- Page 1 ---\n\n第一頁", "--- Page 2 ---\n\n第二頁"])
    end

    it "skips pages that came back empty" do
      result = page_texts(payload(page(0, "有字"), page(1, "   ")))

      expect(result.size).to eq(1)
      expect(result.first).to include("有字")
    end

    it "replaces a table degraded into column-index noise" do
      noise = "<table><tr>" + (1..40).map { |i| "<th>Col#{i}</th>" }.join

      result = page_texts(payload(page(0, noise, "length")))

      expect(result.first).to include("(unreadable table)")
      expect(result.join).not_to include("<th>Col40</th>")
    end

    it "replaces a page filled with a repeated glyph" do
      result = page_texts(payload(page(0, "二" * 300, "length")))

      expect(result.first).to include("(unreadable table)")
    end

    it "replaces spaced-out alternating repeats" do
      result = page_texts(payload(page(0, "n m " * 200, "length")))

      expect(result.first).to include("(unreadable table)")
    end

    it "keeps a page whose repeated run is only a small tail" do
      prose = "這是一段正常的正文，內容連貫而且沒有重複。" * 20

      result = page_texts(payload(page(0, "#{prose}#{'二' * 40}", "length")))

      expect(result.first).to include("這是一段正常的正文")
      expect(result.first).not_to include("unreadable")
    end

    it "marks a truncated page without discarding its text" do
      result = page_texts(payload(page(0, "正常正文" * 100, "length")))

      expect(result.first).to include("(truncated)")
      expect(result.first).to include("正常正文")
    end

    it "leaves complete pages unmarked" do
      result = page_texts(payload(page(0, "完整的一頁", "stop")))

      expect(result.first).not_to include("truncated")
      expect(result.first).not_to include("unreadable")
    end
  end

  describe "#unusable?" do
    it "accepts coherent prose" do
      expect(unusable?("這是正常的段落，沒有重複的內容。")).to be(false)
    end

    it "accepts prose that repeats a phrase" do
      expect(unusable?("正常正文" * 100)).to be(false)
    end

    it "rejects a column-index table" do
      text = "<table><tr>" + (1..30).map { |i| "<th>Col#{i}</th>" }.join

      expect(unusable?(text)).to be(true)
    end

    it "rejects a run that covers most of the page" do
      expect(unusable?("#{'地 ' * 400}")).to be(true)
    end

    it "ignores very short pages" do
      expect(unusable?("二二二")).to be(false)
    end
  end

  describe "#estimate_seconds" do
    it "grows with the page count, the main cost" do
      expect(estimate_seconds(0, 100)).to eq(20)
    end

    it "adds the upload cost per megabyte" do
      expect(estimate_seconds(10 * 1024 * 1024, 0)).to eq(3)
    end

    it "falls back to the upload term when there is no page count" do
      expect(estimate_seconds(4 * 1024 * 1024, nil)).to eq(1)
    end

    it "keeps the largest legal upload under the 150s warning threshold" do
      expect(estimate_seconds(MAX_BYTES, MAX_PAGES)).to be < 150
    end
  end

  describe "#resolve_provider" do
    def entry(base_url, api_key, type = nil)
      { "base_url" => base_url, "api_key" => api_key, "type" => type }.compact
    end

    it "reads the provider marked type: default" do
      config = {
        "models" => [
          entry("https://api.deepseek.com", "sk-direct"),
          entry("https://api.openclacky.com", "clacky-platform", "default")
        ]
      }

      resolved = resolve_provider(config)

      expect(resolved["via"]).to eq("gateway")
      expect(resolved["base_url"]).to eq("https://api.openclacky.com")
      expect(resolved["api_key"]).to eq("clacky-platform")
    end

    it "uses the default provider when it is api.deepseek.com" do
      config = { "models" => [entry("https://api.deepseek.com", "sk-direct", "default")] }

      resolved = resolve_provider(config)

      expect(resolved["via"]).to eq("direct")
      expect(resolved["base_url"]).to eq("https://api.deepseek.com")
    end

    it "ignores a gateway entry that is not the default provider" do
      config = {
        "models" => [
          entry("https://api.openclacky.com", "clacky-platform"),
          entry("https://api.deepseek.com", "sk-direct", "default")
        ]
      }

      expect(resolve_provider(config)["via"]).to eq("direct")
    end

    it "reports a default provider that cannot serve OCR" do
      config = { "models" => [entry("https://api.minimaxi.com/v1", "sk-other", "default")] }

      error = resolve_provider(config)["error"]

      expect(error).to include("https://api.minimaxi.com/v1")
      expect(error).to include("openclacky.com")
      expect(error).to include("api.deepseek.com")
    end

    it "reports a default provider with an empty api_key" do
      config = { "models" => [entry("https://api.openclacky.com", "", "default")] }

      expect(resolve_provider(config)["error"]).to include("no api_key")
    end

    it "reports a config with no default provider" do
      expect(resolve_provider("models" => [entry("https://api.openclacky.com", "clacky")])["error"])
        .to include("type: \"default\"")
      expect(resolve_provider({})["error"]).to include("type: \"default\"")
      expect(resolve_provider(nil)["error"]).to include("type: \"default\"")
    end
  end

  describe "#ocr_uri" do
    it "appends the tools path to a bare host" do
      expect(ocr_uri("https://api.openclacky.com").to_s).to eq("https://api.openclacky.com/v1/tools/ocr")
    end

    it "tolerates a trailing slash" do
      expect(ocr_uri("https://api.deepseek.com/").to_s).to eq("https://api.deepseek.com/v1/tools/ocr")
    end

    it "drops an existing /v1 suffix instead of doubling it" do
      expect(ocr_uri("https://api.deepseek.com/v1").to_s).to eq("https://api.deepseek.com/v1/tools/ocr")
    end

    it "keeps an explicit http scheme for a local gateway" do
      expect(ocr_uri("http://127.0.0.1:3100").to_s).to eq("http://127.0.0.1:3100/v1/tools/ocr")
    end
  end

  describe "#post_ocr" do
    around do |example|
      @hits = []
      @gateway = start_stub do |req, res|
        @hits << [req.path]
        res.status = @gateway_status
      end
      example.run
    ensure
      stop_stub(@gateway)
    end

    let(:scan) do
      path = File.join(Dir.tmpdir, "ocr-spec-#{Process.pid}.pdf")
      File.binwrite(path, "%PDF-1.4 fake scan bytes")
      path
    end

    after { File.delete(scan) if File.exist?(scan) }

    def config_for(gateway_url)
      { "base_url" => gateway_url, "api_key" => "clacky-platform", "via" => "gateway" }
    end

    it "posts the scan to the resolved endpoint" do
      @gateway_status = 200
      response = post_ocr(scan, config_for(@gateway))

      expect(response.code).to eq("200")
      expect(@hits).to eq([["/v1/tools/ocr"]])
    end

    it "surfaces a 404 instead of retrying somewhere else" do
      @gateway_status = 404
      response = post_ocr(scan, config_for(@gateway))

      expect(response.code).to eq("404")
      expect(@hits).to eq([["/v1/tools/ocr"]])
    end
  end

  private def start_stub(&handler)
    server = WEBrick::HTTPServer.new(
      Port: 0,
      BindAddress: "127.0.0.1",
      Logger: WEBrick::Log.new(File::NULL),
      AccessLog: []
    )
    server.mount_proc("/", &handler)
    Thread.new { server.start }
    "http://127.0.0.1:#{server.config[:Port]}"
  ensure
    @stub_servers = (@stub_servers || []) << server
  end

  private def stop_stub(url)
    return if url.nil?

    port = URI(url).port
    server = (@stub_servers || []).find { |s| s.config[:Port] == port }
    server&.shutdown
  end
end
