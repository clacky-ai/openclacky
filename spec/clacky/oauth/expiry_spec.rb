# frozen_string_literal: true

require "spec_helper"
require "clacky/oauth"

RSpec.describe Clacky::OAuth::Expiry do
  let(:now) { 1_700_000_000 }

  it "reads a relative expires_in value in seconds" do
    expect(described_class.seconds({ "expires_in" => 3600 }, now: now)).to eq(3600)
  end

  it "reads MiniMax's expired_in as an absolute millisecond timestamp" do
    payload = { "expired_in" => (now + 900) * 1000 }
    expect(described_class.seconds(payload, now: now)).to eq(900)
  end

  it "reads an absolute seconds timestamp" do
    payload = { "expired_in" => now + 600 }
    expect(described_class.seconds(payload, now: now)).to eq(600)
  end

  it "returns nil for missing, zero, or already-expired values" do
    expect(described_class.seconds({}, now: now)).to be_nil
    expect(described_class.seconds({ "expires_in" => 0 }, now: now)).to be_nil
    expect(described_class.seconds({ "expired_in" => (now - 10) * 1000 }, now: now)).to be_nil
    expect(described_class.seconds(nil, now: now)).to be_nil
  end
end
