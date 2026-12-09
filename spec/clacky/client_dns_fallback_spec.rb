# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Client do
  let(:client) { described_class.new("test-key", base_url: "https://api.example.com", model: "gpt-4") }

  def dns_error(message = "Failed to open TCP connection to api.example.com:443 (getaddrinfo: Temporary failure in name resolution)")
    Faraday::ConnectionFailed.new(message)
  end

  describe "#dns_resolution_failure?" do
    it "matches the macOS EAI_NONAME wording" do
      err = dns_error("Failed to open TCP connection to api.example.com:443 (getaddrinfo(3): nodename nor servname provided, or not known)")
      expect(client.dns_resolution_failure?(err)).to be(true)
    end

    it "matches the EAI_AGAIN wording" do
      expect(client.dns_resolution_failure?(dns_error)).to be(true)
    end

    it "matches the EAI_FAIL wording" do
      err = dns_error("getaddrinfo: Non-recoverable failure in name resolution")
      expect(client.dns_resolution_failure?(err)).to be(true)
    end

    it "matches when only the wrapped exception carries the DNS cause" do
      err = Faraday::ConnectionFailed.new("Failed to open TCP connection")
      allow(err).to receive(:wrapped_exception).and_return(RuntimeError.new("getaddrinfo: Temporary failure in name resolution"))
      expect(client.dns_resolution_failure?(err)).to be(true)
    end

    it "ignores non-DNS connection failures" do
      expect(client.dns_resolution_failure?(Faraday::ConnectionFailed.new("Connection refused - connect(2)"))).to be(false)
      expect(client.dns_resolution_failure?(Faraday::TimeoutError.new("execution expired"))).to be(false)
    end
  end

  describe "#prepare_dns_fallback!" do
    let(:fake_dns) do
      Struct.new(:ip, :timeouts) do
        def getaddress(_host)
          ip
        end
      end.new("93.184.216.34", nil)
    end

    around do |example|
      keys = %w[https_proxy HTTPS_PROXY http_proxy HTTP_PROXY all_proxy ALL_PROXY]
      saved = keys.map { |key| [key, ENV[key]] }
      keys.each { |key| ENV.delete(key) }
      example.run
    ensure
      saved.each { |key, value| value ? ENV[key] = value : ENV.delete(key) }
    end

    before do
      allow(Resolv::DNS).to receive(:open).and_yield(fake_dns)
    end

    it "resolves the host and arms a one-shot IP for the retry" do
      allow(client).to receive(:reset_connections!)

      expect(client.prepare_dns_fallback!).to be(true)
      expect(client.instance_variable_get(:@dns_fallback_ip)).to eq("93.184.216.34")
      expect(client).to have_received(:reset_connections!)
    end

    it "caps the Resolv query at 1s so a dead nameserver cannot stall the retry" do
      client.prepare_dns_fallback!
      expect(fake_dns.timeouts).to eq(1)
    end

    it "returns false without touching Resolv when a proxy is configured" do
      ENV["https_proxy"] = "http://127.0.0.1:7890"
      allow(Faraday).to receive(:ignore_env_proxy).and_return(false)

      expect(client.prepare_dns_fallback!).to be(false)
      expect(Resolv::DNS).not_to have_received(:open)
      expect(client.instance_variable_get(:@dns_fallback_ip)).to be_nil
    end

    it "returns false for a numeric base_url" do
      numeric = described_class.new("test-key", base_url: "http://127.0.0.1:19999", model: "gpt-4")
      expect(numeric.prepare_dns_fallback!).to be(false)
      expect(Resolv::DNS).not_to have_received(:open)
    end

    it "returns false and resets connections when Resolv cannot resolve either" do
      allow(Resolv::DNS).to receive(:open).and_raise(Resolv::ResolvError, "DNS result has no information")
      allow(client).to receive(:reset_connections!)

      expect(client.prepare_dns_fallback!).to be(false)
      expect(client.instance_variable_get(:@dns_fallback_ip)).to be_nil
      expect(client).to have_received(:reset_connections!)
    end
  end

  describe "#configure_adapter (private)" do
    let(:conn) { double("Faraday connection") }

    def capture_adapter(conn)
      captured = nil
      allow(conn).to receive(:adapter) { |name, &block| captured = [name, block] }
      yield
      captured
    end

    it "dials the pending IP and clears it afterwards" do
      client.instance_variable_set(:@dns_fallback_ip, "93.184.216.34")
      name, block = capture_adapter(conn) { client.send(:configure_adapter, conn) }

      expect(name).to eq(:net_http)
      http = double("Net::HTTP", proxy?: false)
      expect(http).to receive(:ipaddr=).with("93.184.216.34")
      block.call(http)
      expect(client.instance_variable_get(:@dns_fallback_ip)).to be_nil
    end

    it "keeps the default adapter when no IP is pending" do
      expect(conn).to receive(:adapter).with(Faraday.default_adapter)
      client.send(:configure_adapter, conn)
    end

    it "leaves Net::HTTP alone when a proxy handles the connection" do
      client.instance_variable_set(:@dns_fallback_ip, "93.184.216.34")
      _name, block = capture_adapter(conn) { client.send(:configure_adapter, conn) }

      http = double("Net::HTTP", proxy?: true)
      expect(http).not_to receive(:ipaddr=)
      block.call(http)
    end
  end

  describe "#test_connection DNS fallback" do
    it "retries once through the fallback and surfaces the original error if it fails again" do
      calls = 0
      allow(client).to receive(:openai_connection) do
        calls += 1
        raise dns_error
      end
      allow(client).to receive(:prepare_dns_fallback!).and_return(true)

      result = client.test_connection(model: "gpt-4")

      expect(calls).to eq(2)
      expect(client).to have_received(:prepare_dns_fallback!).once
      expect(result[:success]).to be(false)
      expect(result[:error]).to include("getaddrinfo")
    end

    it "does not retry when the failure is not resolution-related" do
      allow(client).to receive(:openai_connection).and_raise(Faraday::ConnectionFailed.new("Connection refused - connect(2)"))
      expect(client).not_to receive(:prepare_dns_fallback!)

      expect(client.test_connection(model: "gpt-4")[:success]).to be(false)
    end

    it "does not retry when Resolv cannot resolve the host either" do
      allow(client).to receive(:openai_connection).and_raise(dns_error)
      allow(client).to receive(:prepare_dns_fallback!).and_return(false)

      result = client.test_connection(model: "gpt-4")

      expect(client).to have_received(:prepare_dns_fallback!).once
      expect(result[:success]).to be(false)
    end
  end
end
