# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Telemetry do
  describe ".task!" do
    around do |example|
      original = ENV["CLACKY_TELEMETRY"]
      ENV.delete("CLACKY_TELEMETRY")
      example.run
    ensure
      ENV["CLACKY_TELEMETRY"] = original if original
    end

    it "reports structured error_code and http_status from the agent result" do
      posted = []
      client = instance_double(Clacky::PlatformHttpClient, post: nil)
      allow(client).to receive(:post) { |path, payload| posted << [path, payload] }
      allow(Clacky::PlatformHttpClient).to receive(:new).and_return(client)
      allow(Clacky::ThreadRegistry).to receive(:spawn).and_yield

      described_class.task!(result: {
        model: "kimi-k3",
        status: "error",
        error: "Access denied",
        error_code: "model_not_allowed",
        http_status: 403
      })

      path, payload = posted.first
      expect(path).to eq("/api/v1/telemetry/task")
      expect(payload[:error_kind]).to eq("Access denied")
      expect(payload[:error_code]).to eq("model_not_allowed")
      expect(payload[:http_status]).to eq(403)
    end
  end
end
