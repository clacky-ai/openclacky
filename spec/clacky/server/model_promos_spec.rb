# frozen_string_literal: true

require "spec_helper"
require "clacky/server/models_client"

RSpec.describe Clacky::Server::ModelPromos do
  before { described_class.reset_cache! }
  after { described_class.reset_cache! }

  def stub_fetch(body, status: 200)
    conn = double("faraday_connection")
    allow(conn).to receive(:options).and_return(double("options").as_null_object)
    response = double(
      "faraday_response",
      status: status,
      body: body,
      success?: status.between?(200, 299)
    )
    allow(conn).to receive(:get).and_return(response)
    allow(Faraday).to receive(:new).with(hash_including(url: "https://api.openclacky.com/model-promos")).and_return(conn)
    conn
  end

  describe ".fetch" do
    it "parses the promo table keyed by lowercased model alias" do
      stub_fetch(JSON.generate(
        "promo_version" => 1,
        "promos" => {
          "abs-claude-sonnet-5" => { "rate" => 0.5, "reason" => "channel" },
          "oc-kimi-k3" => { "rate" => 0.9, "reason" => "channel", "ends_at" => "2027-01-31T23:59:59+08:00" }
        }
      ))

      promos = described_class.fetch

      expect(promos.keys).to contain_exactly("abs-claude-sonnet-5", "oc-kimi-k3")
      expect(promos["abs-claude-sonnet-5"]).to eq(rate: 0.5, reason: "channel")
      expect(promos["oc-kimi-k3"]).to include(
        rate: 0.9, reason: "channel", ends_at: "2027-01-31T23:59:59+08:00"
      )
    end

    it "is authoritative when the gateway returns no promos" do
      stub_fetch(JSON.generate("promo_version" => 1, "promos" => {}))

      expect(described_class.fetch).to eq({})
    end

    it "skips promos with an invalid rate" do
      stub_fetch(JSON.generate(
        "promo_version" => 1,
        "promos" => {
          "abs-claude-sonnet-5" => { "rate" => 1.5, "reason" => "channel" },
          "oc-kimi-k3" => { "rate" => 0.9, "reason" => "channel" }
        }
      ))

      promos = described_class.fetch

      expect(promos.keys).to contain_exactly("oc-kimi-k3")
    end

    it "returns nil for gateways that predate promo metadata" do
      stub_fetch(JSON.generate("promos" => { "oc-kimi-k3" => { "rate" => 0.9 } }))

      expect(described_class.fetch).to be_nil
    end

    it "returns nil when an older gateway has no /model-promos endpoint" do
      stub_fetch("404 page not found", status: 404)

      expect(described_class.fetch).to be_nil
    end

    it "returns nil on HTTP failure and caches the failure briefly" do
      conn = stub_fetch("boom", status: 500)
      expect(conn).to receive(:get).once.and_return(
        double("faraday_response", status: 500, body: "boom", success?: false)
      )

      expect(described_class.fetch).to be_nil
      expect(described_class.fetch).to be_nil
    end

    it "returns nil on malformed JSON" do
      stub_fetch("not-json")
      expect(described_class.fetch).to be_nil
    end

    it "reuses the successful response within its TTL" do
      body = JSON.generate(
        "promo_version" => 1,
        "promos" => { "abs-claude-sonnet-5" => { "rate" => 0.5, "reason" => "promo" } }
      )
      conn = double("faraday_connection")
      allow(conn).to receive(:options).and_return(double("options").as_null_object)
      expect(conn).to receive(:get).once.and_return(
        double("faraday_response", status: 200, success?: true, body: body)
      )
      expect(Faraday).to receive(:new).with(hash_including(url: "https://api.openclacky.com/model-promos")).and_return(conn)

      2.times { described_class.fetch }
    end

    it "does not send a user API key" do
      conn = double("faraday_connection")
      allow(conn).to receive(:options).and_return(double("options").as_null_object)
      expect(conn).to receive(:get) do |&block|
        req = double("faraday_request", headers: {})
        block.call(req)
        expect(req.headers).not_to have_key("Authorization")
        double("faraday_response", status: 200, success?: true,
               body: JSON.generate("promo_version" => 1, "promos" => {}))
      end
      allow(Faraday).to receive(:new).and_return(conn)

      expect(described_class.fetch).to eq({})
    end
  end
end
