# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require "clacky/server/http_server"
require "clacky/agent_config"
require "clacky/media/generator"

require_relative "../../support/http_server_spec_helpers"

RSpec.describe Clacky::Server::HttpServer, "media routes" do
  include HttpServerSpecHelpers

  let(:tmpdir) { Dir.mktmpdir("clacky_http_media_spec") }
  let(:config_file) { File.join(tmpdir, "config.yml") }

  after { FileUtils.rm_rf(tmpdir) }

  def build_config(models)
    cfg = Clacky::AgentConfig.new(models: models)
    stub_const("Clacky::AgentConfig::CONFIG_FILE", config_file)
    cfg
  end

  describe "GET /api/media/types" do
    it "reports configured=false for every modality when no media model exists" do
      cfg = build_config([
        { "model" => "some-chat-model", "api_key" => "k",
          "base_url" => "https://example.invalid/v1", "type" => "default" }
      ])
      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "GET", path: "/api/media/types")
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(200)
        body = parsed_body(res)
        %w[image video audio].each do |t|
          expect(body[t]).to eq("configured" => false, "source" => "off")
        end
      end
    end

    it "reports the configured image model" do
      cfg = build_config([
        { "model" => "some-chat-model", "api_key" => "k",
          "base_url" => "https://example.invalid/v1", "type" => "default" },
        { "model" => "or-gpt-image-1", "api_key" => "clacky-x",
          "base_url" => "https://api.openclacky.com", "type" => "image" }
      ])
      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "GET", path: "/api/media/types")
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(200)
        body = parsed_body(res)
        expect(body["image"]).to include(
          "configured" => true,
          "model"      => "or-gpt-image-1",
          "base_url"   => "https://api.openclacky.com"
        )
        expect(body["video"]).to eq("configured" => false, "source" => "off")
        expect(body["audio"]).to eq("configured" => false, "source" => "off")
      end
    end
  end

  describe "POST /api/media/image" do
    let(:image_models) do
      [
        { "model" => "abs-claude-sonnet-4-6", "api_key" => "clacky-x",
          "base_url" => "https://api.openclacky.com", "type" => "default" },
        { "model" => "or-gpt-image-1", "api_key" => "clacky-x",
          "base_url" => "https://api.openclacky.com", "type" => "image" }
      ]
    end

    context "with a MiniMax H3 image model" do
      let(:stubs) { Faraday::Adapter::Test::Stubs.new }
      let(:model) { "MiniMax-H3-Image" }
      let(:base_url) { "https://api.minimax.io/v1" }

      before do
        allow(Faraday).to receive(:new).and_wrap_original do |original, **options, &setup|
          original.call(**options) do |conn|
            setup.call(conn)
            conn.adapter :test, stubs
          end
        end
      end

      let(:config) { build_config([{ "type" => "image", "model" => model, "base_url" => base_url, "api_key" => "example" }]) }

      def generate(overrides = {})
        body = { "prompt" => "a cat", "aspect_ratio" => "square", "output_dir" => tmpdir }.merge(overrides)
        with_server(agent_config: config) do |server|
          res = fake_res
          dispatch(server, fake_req(method: "POST", path: "/api/media/image", body: body), res)
          parsed_body(res)
        end
      end

      it "saves a PNG from the international endpoint" do
        expect(Clacky::Providers.image_models("minimax")).to eq(%w[MiniMax-H3-Image MiniMax-H3-Image-Highspeed])
        stubs.post("/v1/images/generations") do |env|
          expect(env.url.host).to eq("api.minimax.io")
          expect(env.request.timeout).to eq(600)
          expect(env.request_headers["Authorization"]).to eq("Bearer example")
          expect(JSON.parse(env.body)).to eq("model" => model, "prompt" => "a cat", "n" => 1,
                                            "size" => "1024x1024", "response_format" => "b64_json", "output_format" => "png")
          [200, {}, { data: [{ b64_json: Base64.strict_encode64("pixels") }] }.to_json]
        end
        result = generate
        expect(result).to include("success" => true, "provider" => "minimax")
        expect(File.binread(result.fetch("image"))).to eq("pixels")
      end

      context "with the mainland chat preset and Highspeed model" do
        let(:base_url) { "https://api.minimaxi.com/v1" }
        let(:model) { "MiniMax-H3-Image-Highspeed" }

        it "uses the mainland image endpoint and keeps the successful item in a mixed response" do
          stubs.post("/v1/images/generations") do |env|
            expect(env.url.host).to eq("api.minimax.cn")
            expect(JSON.parse(env.body)).to include("model" => model, "n" => 2)
            [200, {}, { data: [{ error: { code: "1000", message: "generation failed" } },
                               { url: "https://example.test/image.png" }] }.to_json]
          end
          result = Clacky::Media::Generator.new(config).generate_image(prompt: "two cats", n: 2)
          expect(result).to include("success" => true, "image" => "https://example.test/image.png")
        end
      end

      it "reports a generation failure without a second submission" do
        calls = 0
        stubs.post("/v1/images/generations") do
          calls += 1
          [422, {}, { error: { type: "unprocessable_entity_error", message: "no image generated" },
                      data: [{ error: { code: "1027", message: "output image failed content safety check" } }] }.to_json]
        end
        expect(generate).to include("success" => false, "error_type" => "api_error", "error" => include("no image generated"))
        expect(calls).to eq(1)
      end

      it "declines image edits before submission" do
        result = generate("image" => Base64.strict_encode64("input"))
        expect(result).to include("success" => false, "error_type" => "invalid_argument", "error" => include("text-to-image"))
      end
    end

    it "rejects an empty prompt with 422" do
      cfg = build_config(image_models)
      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "POST", path: "/api/media/image",
                       body: { "prompt" => "  " })
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(422)
        expect(parsed_body(res)).to include("error")
      end
    end

    it "rejects malformed JSON as a missing prompt (422)" do
      cfg = build_config(image_models)
      with_server(agent_config: cfg) do |server|
        req = double("req",
          request_method: "POST",
          path:           "/api/media/image",
          body:           "not json{",
          query_string:   "",
          "[]":           nil
        )
        allow(req).to receive(:instance_variable_get).and_return(nil)
        allow(req).to receive(:[]).and_return(nil)
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(422)
        expect(parsed_body(res)["error"]).to include("prompt")
      end
    end

    it "returns 422 with not_configured when no type=image model is set" do
      cfg = build_config([
        { "model" => "some-chat-model", "api_key" => "k",
          "base_url" => "https://example.invalid/v1", "type" => "default" }
      ])
      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "POST", path: "/api/media/image",
                       body: { "prompt" => "a cat" })
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(422)
        body = parsed_body(res)
        expect(body["success"]).to be false
        expect(body["error_type"]).to eq("not_configured")
      end
    end

    it "delegates to the Generator and returns 200 on success" do
      cfg = build_config(image_models)
      fake_result = {
        "success"      => true,
        "image"        => "/tmp/work/assets/generated/img.png",
        "model"        => "or-gpt-image-1",
        "provider"     => "openclacky",
        "prompt"       => "a cat",
        "aspect_ratio" => "square",
        "size"         => "1024x1024"
      }
      expect_any_instance_of(Clacky::Media::Generator).to receive(:generate_image) do |_, **kwargs|
        expect(kwargs[:prompt]).to eq("a cat")
        expect(kwargs[:aspect_ratio]).to eq("square")
        expect(kwargs[:output_dir]).to be_a(String)
        fake_result
      end

      with_server(agent_config: cfg) do |server|
        req = fake_req(
          method: "POST",
          path:   "/api/media/image",
          body:   { "prompt" => "a cat", "aspect_ratio" => "square" }
        )
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(200)
        body = parsed_body(res)
        expect(body["success"]).to be true
        expect(body["image"]).to eq("/tmp/work/assets/generated/img.png")
      end
    end

    it "passes through a caller-supplied output_dir" do
      cfg = build_config(image_models)
      Dir.mktmpdir do |out|
        captured = nil
        expect_any_instance_of(Clacky::Media::Generator).to receive(:generate_image) do |_, **kwargs|
          captured = kwargs[:output_dir]
          { "success" => true, "image" => "x" }
        end

        with_server(agent_config: cfg) do |server|
          req = fake_req(
            method: "POST",
            path:   "/api/media/image",
            body:   { "prompt" => "x", "output_dir" => out }
          )
          res = fake_res
          dispatch(server, req, res)
          expect(captured).to eq(out)
        end
      end
    end

    it "defaults aspect_ratio to landscape when omitted" do
      cfg = build_config(image_models)
      captured = nil
      expect_any_instance_of(Clacky::Media::Generator).to receive(:generate_image) do |_, **kwargs|
        captured = kwargs[:aspect_ratio]
        { "success" => true, "image" => "x" }
      end

      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "POST", path: "/api/media/image",
                       body: { "prompt" => "x" })
        res = fake_res
        dispatch(server, req, res)
        expect(captured).to eq("landscape")
      end
    end

    it "returns 422 with error body when the Generator fails" do
      cfg = build_config(image_models)
      expect_any_instance_of(Clacky::Media::Generator).to receive(:generate_image).and_return(
        "success"    => false,
        "image"      => nil,
        "error"      => "Upstream 401: bad key",
        "error_type" => "api_error"
      )

      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "POST", path: "/api/media/image",
                       body: { "prompt" => "x" })
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(422)
        body = parsed_body(res)
        expect(body["success"]).to be false
        expect(body["error_type"]).to eq("api_error")
      end
    end

    it "returns 500 when Generator raises an unexpected exception" do
      cfg = build_config(image_models)
      expect_any_instance_of(Clacky::Media::Generator).to receive(:generate_image)
        .and_raise(RuntimeError.new("boom"))

      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "POST", path: "/api/media/image",
                       body: { "prompt" => "x" })
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(500)
        expect(parsed_body(res)["error"]).to include("boom")
      end
    end
  end

  describe "GET /api/media/video/status" do
    let(:video_models) do
      [{ "model" => "doubao-seedance-2-0-260128", "api_key" => "ark-x",
         "base_url" => "https://ark.cn-beijing.volces.com/api/v3", "type" => "video" }]
    end

    it "rejects a missing task_id with 422" do
      cfg = build_config(video_models)
      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "GET", path: "/api/media/video/status", query_string: "")
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(422)
        expect(parsed_body(res)["error"]).to include("task_id")
      end
    end

    it "delegates to the Generator and returns 200 for a running task" do
      cfg = build_config(video_models)
      expect_any_instance_of(Clacky::Media::Generator).to receive(:video_status) do |_, **kwargs|
        expect(kwargs[:task_id]).to eq("cgt-abc")
        { "success" => true, "status" => "running", "task_id" => "cgt-abc" }
      end

      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "GET", path: "/api/media/video/status", query_string: "task_id=cgt-abc")
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(200)
        body = parsed_body(res)
        expect(body["status"]).to eq("running")
      end
    end

    it "returns 200 with the local video path when the task has succeeded" do
      cfg = build_config(video_models)
      expect_any_instance_of(Clacky::Media::Generator).to receive(:video_status)
        .and_return("success" => true, "status" => "succeeded", "video" => "/tmp/work/assets/generated/vid.mp4")

      with_server(agent_config: cfg) do |server|
        req = fake_req(method: "GET", path: "/api/media/video/status", query_string: "task_id=cgt-abc")
        res = fake_res
        dispatch(server, req, res)
        expect(res.status).to eq(200)
        body = parsed_body(res)
        expect(body["status"]).to eq("succeeded")
        expect(body["video"]).to eq("/tmp/work/assets/generated/vid.mp4")
      end
    end
  end
end
