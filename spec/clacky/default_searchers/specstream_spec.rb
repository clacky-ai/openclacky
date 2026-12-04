# frozen_string_literal: true

require "open3"
require "rbconfig"
require "webrick"

SPECSTREAM_SEARCHER = File.expand_path("../../../lib/clacky/default_searchers/specstream.rb", __dir__)

# The searcher runs as a standalone subprocess and defines top-level helpers.
# It is evaluated inside an anonymous module here so those helpers do not
# replace same-named ones from the bundled parsers loaded by other specs. The
# `__FILE__ == $PROGRAM_NAME` guard keeps `main` from running on load.
RSpec.describe "specstream.rb searcher" do
  let(:searcher) do
    mod = Module.new
    mod.module_eval(File.read(SPECSTREAM_SEARCHER), SPECSTREAM_SEARCHER)
    Object.new.extend(mod)
  end

  describe "#search_uri" do
    it "requests the fast tier with the query and result count" do
      uri = searcher.search_uri("ruby gems", 5)
      params = URI.decode_www_form(uri.query).to_h

      expect(uri.to_s).to start_with("https://api.specstream.ai/v1/web-search?")
      expect(params).to eq("q" => "ruby gems", "num" => "5", "speed" => "fast")
    end

    it "caps the result count at 20" do
      params = URI.decode_www_form(searcher.search_uri("q", 50).query).to_h

      expect(params["num"]).to eq("20")
    end
  end

  describe "#parse_results" do
    it "reads sources under data" do
      payload = { "data" => { "sources" => [
        { "url" => "https://a.example", "title" => "A", "snippet" => "first  result\n", "published" => nil }
      ] } }

      expect(searcher.parse_results(payload)).to eq(
        [{ "title" => "A", "url" => "https://a.example", "snippet" => "first result" }]
      )
    end

    it "ignores a top-level sources array" do
      payload = { "sources" => [{ "url" => "https://a.example", "title" => "A" }] }

      expect(searcher.parse_results(payload)).to eq([])
    end

    it "falls back to highlights when the snippet is empty" do
      payload = { "data" => { "sources" => [
        { "url" => "https://a.example", "title" => "A", "snippet" => "", "highlights" => %w[one two] }
      ] } }

      expect(searcher.parse_results(payload).first["snippet"]).to eq("one two")
    end

    it "skips entries without a url" do
      payload = { "data" => { "sources" => [{ "title" => "no url" }, "junk", { "url" => "https://b.example" }] } }

      expect(searcher.parse_results(payload).map { |r| r["url"] }).to eq(["https://b.example"])
    end

    it "returns nothing when data is missing" do
      expect(searcher.parse_results({})).to eq([])
      expect(searcher.parse_results(nil)).to eq([])
    end
  end

  describe "#fetch" do
    around do |example|
      @requests = []
      @server = WEBrick::HTTPServer.new(
        Port: 0, BindAddress: "127.0.0.1", Logger: WEBrick::Log.new(File::NULL), AccessLog: []
      )
      @server.mount_proc("/") do |req, res|
        @requests << req
        res.status = @status
        res["Content-Type"] = "application/json"
        res.body = @body
      end
      thread = Thread.new { @server.start }
      example.run
    ensure
      @server&.shutdown
      thread&.join(2)
    end

    let(:api_url) { "http://127.0.0.1:#{@server.config[:Port]}/v1/web-search" }

    it "sends the key as a Bearer token" do
      @status = 200
      @body = JSON.generate("data" => { "sources" => [] })

      response = searcher.fetch(searcher.search_uri("hello", 3, api_url), "ss-test")

      expect(response.code).to eq("200")
      expect(@requests.first["Authorization"]).to eq("Bearer ss-test")
      expect(@requests.first.query).to include("q" => "hello", "num" => "3", "speed" => "fast")
    end

    it "surfaces the API error message" do
      @status = 402
      @body = JSON.generate("error" => { "code" => "insufficient_credit", "message" => "Out of credit" })

      response = searcher.fetch(searcher.search_uri("hello", 3, api_url), "ss-test")

      expect(response.code).to eq("402")
      expect(searcher.error_message(response)).to eq("Out of credit")
    end
  end

  describe "CLI" do
    def run_cli(*args, key: "")
      Open3.capture3({ "CLACKY_SEARCH_KEY" => key }, RbConfig.ruby, SPECSTREAM_SEARCHER, *args)
    end

    it "fails without a key" do
      _out, err, status = run_cli("hello")

      expect(status.success?).to be(false)
      expect(err).to include("SpecStream API key is not configured")
    end

    it "fails without a query" do
      _out, err, status = run_cli("", key: "ss-test")

      expect(status.success?).to be(false)
      expect(err).to include("Usage")
    end
  end
end
