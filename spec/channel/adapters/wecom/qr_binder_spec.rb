# frozen_string_literal: true

require "spec_helper"
require "clacky/server/channel/adapters/wecom/qr_binder"

RSpec.describe Clacky::Channel::Adapters::Wecom::QrBinder do
  subject(:binder) { described_class.new }

  describe "#create_task" do
    it "returns the scode and auth url" do
      response = { "data" => { "scode" => "S1", "auth_url" => "https://work.weixin.qq.com/ai/qc/auth?code=S1" } }
      expect(binder).to receive(:get_json)
        .with("/ai/qc/generate", hash_including(source: "openclacky"))
        .and_return(response)

      result = binder.create_task
      expect(result[:scode]).to eq("S1")
      expect(result[:auth_url]).to eq("https://work.weixin.qq.com/ai/qc/auth?code=S1")
    end

    it "raises when the response lacks a scode" do
      allow(binder).to receive(:get_json).and_return({ "data" => { "auth_url" => "https://work.weixin.qq.com/x" } })
      expect { binder.create_task }.to raise_error(described_class::BindError, /scode/)
    end

    it "raises when the auth url points at another host" do
      response = { "data" => { "scode" => "S1", "auth_url" => "https://evil.example.com/ai/qc/auth" } }
      allow(binder).to receive(:get_json).and_return(response)
      expect { binder.create_task }.to raise_error(described_class::BindError, /auth_url/)
    end

    it "raises when the response is not a JSON object" do
      allow(binder).to receive(:get_json).and_return(["unexpected"])
      expect { binder.create_task }.to raise_error(described_class::BindError, /scode/)
    end
  end

  describe "#poll" do
    it "returns pending while the code has not been scanned" do
      allow(binder).to receive(:get_json).and_return({ "data" => { "status" => "init" } })
      expect(binder.poll("S1")[:status]).to eq(:pending)
    end

    it "returns pending for a pending status" do
      allow(binder).to receive(:get_json).and_return({ "data" => { "status" => "pending" } })
      expect(binder.poll("S1")[:status]).to eq(:pending)
    end

    it "returns the bot credentials on success" do
      response = { "data" => { "status" => "success",
                               "bot_info" => { "botid" => "bot123", "secret" => "s3cr3t" } } }
      allow(binder).to receive(:get_json).and_return(response)

      result = binder.poll("S1")
      expect(result[:status]).to eq(:success)
      expect(result[:bot_id]).to eq("bot123")
      expect(result[:secret]).to eq("s3cr3t")
    end

    it "raises when success lacks credentials" do
      response = { "data" => { "status" => "success", "bot_info" => { "botid" => "bot123" } } }
      allow(binder).to receive(:get_json).and_return(response)
      expect { binder.poll("S1") }.to raise_error(described_class::BindError, /credentials/)
    end

    it "reports expired without querying once the code is older than 5 minutes" do
      expect(binder).not_to receive(:get_json)
      result = binder.poll("S1", created_at: Time.now.to_i - 301)
      expect(result[:status]).to eq(:expired)
    end

    it "still queries while the code is within 5 minutes" do
      allow(binder).to receive(:get_json).and_return({ "data" => { "status" => "init" } })
      expect(binder.poll("S1", created_at: Time.now.to_i - 60)[:status]).to eq(:pending)
    end

    it "propagates request errors" do
      allow(binder).to receive(:get_json).and_raise(described_class::BindError.new("HTTP 500 from /ai/qc/query_result"))
      expect { binder.poll("S1") }.to raise_error(described_class::BindError, /HTTP 500/)
    end
  end

  describe "#platform_code" do
    it "maps the host OS to the generate endpoint's plat flag" do
            allow(RbConfig::CONFIG).to receive(:[]).with("host_os").and_return("linux-gnu")
      expect(binder.platform_code).to eq(3)
    end

    it "returns nil for unknown platforms" do
            allow(RbConfig::CONFIG).to receive(:[]).with("host_os").and_return("freebsd13")
      expect(binder.platform_code).to be_nil
    end
  end

  describe "get_json" do
    it "raises on non-2xx responses" do
      res = double("res", code: "500", body: "{}")
      allow(Net::HTTP).to receive(:new).and_return(double("http", :use_ssl= => nil, :open_timeout= => nil, :read_timeout= => nil, request: res))
      expect { binder.send(:get_json, "/ai/qc/generate", source: "openclacky") }
        .to raise_error(described_class::BindError, /HTTP 500/)
    end

    it "raises on non-JSON responses" do
      res = double("res", code: "200", body: "<html>")
      allow(Net::HTTP).to receive(:new).and_return(double("http", :use_ssl= => nil, :open_timeout= => nil, :read_timeout= => nil, request: res))
      expect { binder.send(:get_json, "/ai/qc/generate", source: "openclacky") }
        .to raise_error(described_class::BindError, /non-JSON/)
    end
  end
end
