# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Client do
  around do |example|
    orig = ENV["LANG"]
    ENV["LANG"] = "en_US.UTF-8"
    example.run
  ensure
    ENV["LANG"] = orig
  end

  let(:client) { described_class.new("test-key", base_url: "https://api.example.com", model: "gpt-4") }

  # Helper: build a fake Faraday response
  def fake_response(status:, body:, headers: {})
    Struct.new(:status, :body, :headers).new(status, body, headers)
  end

  # ── check_html_response ───────────────────────────────────────────────────

  describe "#check_html_response (private)" do
    it "raises RetryableError when body starts with <!DOCTYPE" do
      resp = fake_response(status: 200, body: "<!DOCTYPE html><html>500 error</html>")
      expect { client.send(:check_html_response, resp) }
        .to raise_error(Clacky::RetryableError, /HTML error page/)
    end

    it "raises RetryableError when body starts with <!doctype (lowercase)" do
      resp = fake_response(status: 200, body: "<!doctype html><html>bad gateway</html>")
      expect { client.send(:check_html_response, resp) }
        .to raise_error(Clacky::RetryableError, /HTML error page/)
    end

    it "raises RetryableError when body starts with <html" do
      resp = fake_response(status: 200, body: "<html><body>error</body></html>")
      expect { client.send(:check_html_response, resp) }
        .to raise_error(Clacky::RetryableError, /HTML error page/)
    end

    it "drops the retrying hint when the client is one-shot (retry_hint: false)" do
      one_shot = described_class.new("test-key", base_url: "https://api.example.com", model: "gpt-4", retry_hint: false)
      resp = fake_response(status: 200, body: "<!DOCTYPE html><html>502 Bad Gateway</html>")
      expect { one_shot.send(:check_html_response, resp) }
        .to raise_error(Clacky::RetryableError) { |e|
          expect(e.message).to match(/HTML error page/)
          expect(e.message).not_to include("retrying")
        }
    end

    it "does not raise for valid JSON body" do
      resp = fake_response(status: 200, body: '{"content":[]}')
      expect { client.send(:check_html_response, resp) }.not_to raise_error
    end

    it "does not raise for body with leading whitespace before JSON" do
      resp = fake_response(status: 200, body: "  \n{\"content\":[]}")
      expect { client.send(:check_html_response, resp) }.not_to raise_error
    end
  end

  # ── handle_test_response ──────────────────────────────────────────────────

  describe "#handle_test_response" do
    it "uses the plain copy on 500 because a connection test never retries" do
      resp = fake_response(status: 500, body: '{"error":{"message":"boom"}}')
      result = described_class.new("test-key", base_url: "https://api.example.com", model: "gpt-4")
                                .handle_test_response(resp)

      expect(result[:error]).to match(/temporarily unavailable/)
      expect(result[:error]).not_to include("retrying")
    end
  end

  # ── raise_error ───────────────────────────────────────────────────────────

  describe "#raise_error (private)" do
    it "raises RetryableError on 500" do
      resp = fake_response(status: 500, body: '{"error":{"message":"Internal Server Error"}}')
      expect { client.send(:raise_error, resp) }
        .to raise_error(Clacky::RetryableError, /temporarily unavailable.*retrying/)
    end

    it "drops the retrying hint on 500 when the client is one-shot (retry_hint: false)" do
      one_shot = described_class.new("test-key", base_url: "https://api.example.com", model: "gpt-4", retry_hint: false)
      resp = fake_response(status: 500, body: '{"error":{"message":"Internal Server Error"}}')
      expect { one_shot.send(:raise_error, resp) }
        .to raise_error(Clacky::RetryableError) { |e|
          expect(e.message).to match(/temporarily unavailable/)
          expect(e.message).not_to include("retrying")
        }
    end

    it "raises RetryableError on 502" do
      resp = fake_response(status: 502, body: '{"error":{"message":"Bad Gateway"}}')
      expect { client.send(:raise_error, resp) }
        .to raise_error(Clacky::RetryableError, /temporarily unavailable/)
    end

    it "raises RetryableError on 503" do
      resp = fake_response(status: 503, body: '{"error":{"message":"Service Unavailable"}}')
      expect { client.send(:raise_error, resp) }
        .to raise_error(Clacky::RetryableError, /temporarily unavailable/)
    end

    it "raises RetryableError on 429 rate limit" do
      resp = fake_response(status: 429, body: '{"error":{"message":"Too Many Requests"}}')
      expect { client.send(:raise_error, resp) }
        .to raise_error(Clacky::RetryableError, /Rate limit/)
    end

    it "raises non-retryable AgentError on 429 with quota_exceeded code" do
      resp = fake_response(status: 429, body: '{"error":{"code":"quota_exceeded","message":"key quota exceeded"}}')
      expect { client.send(:raise_error, resp) }
        .to raise_error(Clacky::AgentError, /quota exhausted/)
    end

    it "raises AgentError on 401" do
      resp = fake_response(status: 401, body: '{"error":{"message":"Unauthorized"}}')
      expect { client.send(:raise_error, resp) }
        .to raise_error(Clacky::AgentError, /API key is invalid/)
    end

    it "raises BadRequestError on 400" do
      resp = fake_response(status: 400, body: '{"error":{"message":"Bad Request"}}')
      expect { client.send(:raise_error, resp) }
        .to raise_error(Clacky::BadRequestError, /Bad Request/)
    end

    it "raises ModelNotAllowedError with top-up context on 403 model_not_allowed" do
      resp = fake_response(status: 403, body: '{"error":{"code":"model_not_allowed","message":"not available for free trial keys"}}')
      expect { client.send(:raise_error, resp) }.to raise_error(Clacky::ModelNotAllowedError) { |e|
        expect(e.message).to include("or-gemini-3-8-flash")
        expect(e.message).not_to include("[LLM]")
        expect(e.error_code).to eq("model_not_allowed")
      }
    end

    it "raises plain AgentError on other 403 codes" do
      resp = fake_response(status: 403, body: '{"error":{"code":"api_key_revoked","message":"api key revoked"}}')
      expect { client.send(:raise_error, resp) }.to raise_error(Clacky::AgentError) { |e|
        expect(e).not_to be_a(Clacky::InsufficientCreditError)
      }
    end
  end

  # ── send_messages_with_tools retry integration ────────────────────────────

  describe "#send_messages_with_tools" do
    let(:messages) { [{ role: "user", content: "hello" }] }

    # Build a fake Faraday connection that always returns the given response
    def stub_openai_connection(client, response)
      req_stub = double("faraday_request")
      allow(req_stub).to receive(:body=)

      conn = instance_double(Faraday::Connection)
      allow(conn).to receive(:post).and_yield(req_stub).and_return(response)
      client.instance_variable_set(:@openai_connection, conn)
    end

    context "when server returns HTML with status 200 (gateway error page)" do
      it "raises RetryableError instead of JSON parse error" do
        html_resp = fake_response(status: 200, body: "<!DOCTYPE html><html>502 Bad Gateway</html>")
        stub_openai_connection(client, html_resp)

        expect {
          client.send_messages_with_tools(messages, model: "gpt-4", tools: [], max_tokens: 100)
        }.to raise_error(Clacky::RetryableError, /HTML error page/)
      end
    end

    context "when server returns 500" do
      it "raises RetryableError" do
        error_resp = fake_response(status: 500, body: '{"error":{"message":"Internal Server Error"}}')
        stub_openai_connection(client, error_resp)

        expect {
          client.send_messages_with_tools(messages, model: "gpt-4", tools: [], max_tokens: 100)
        }.to raise_error(Clacky::RetryableError, /temporarily unavailable/)
      end
    end
  end
end
