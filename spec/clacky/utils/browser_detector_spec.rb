# frozen_string_literal: true

require "spec_helper"
require "clacky/utils/browser_detector"
require "clacky/server/browser_manager"

RSpec.describe Clacky::Utils::BrowserDetector do
  let(:first_path) { "/profiles/first/DevToolsActivePort" }
  let(:second_path) { "/profiles/second/DevToolsActivePort" }

  before do
    allow(described_class).to receive(:user_data_dirs).and_return(["/profiles/first", "/profiles/second"])
    allow(File).to receive(:read).and_call_original
    allow(File).to receive(:read).with(second_path, encoding: "utf-8").and_raise(Errno::ENOENT, second_path)
    allow(described_class).to receive(:tcp_open?).and_return(true)
  end

  [Errno::EACCES, Errno::EPERM].each do |error_class|
    it "preserves #{error_class} and the path through BrowserManager" do
      allow(File).to receive(:read).with(first_path, encoding: "utf-8").and_raise(error_class, first_path)

      expect { Clacky::BrowserManager.new.mcp_call("list_pages") }.to raise_error(Clacky::AgentError) { |error|
        expect(error.message).to include("Browser data access denied", error_class.name, first_path, "/browser-setup")
        expect(error.message).not_to include("not running")
      }
    end
  end

  it "uses another reachable browser even if an earlier profile is inaccessible" do
    allow(File).to receive(:read).with(first_path, encoding: "utf-8").and_raise(Errno::EPERM, first_path)
    allow(File).to receive(:read).with(second_path, encoding: "utf-8").and_return("9222\n/devtools/browser/test\n")

    expect(described_class.detect).to eq(status: :ok, mode: :ws_endpoint,
                                        value: "ws://127.0.0.1:9222/devtools/browser/test")
  end

  it "returns not_found for missing files" do
    allow(File).to receive(:read).with(first_path, encoding: "utf-8").and_raise(Errno::ENOENT, first_path)
    expect(described_class.detect).to eq(status: :not_found)
  end

  it "returns not_found for malformed files" do
    allow(File).to receive(:read).with(first_path, encoding: "utf-8").and_return("invalid")
    expect(described_class.detect).to eq(status: :not_found)
  end

  it "returns not_found for stale endpoints" do
    allow(File).to receive(:read).with(first_path, encoding: "utf-8").and_return("9222\n/devtools/browser/stale\n")
    allow(described_class).to receive(:tcp_open?).and_return(false)
    expect(described_class.detect).to eq(status: :not_found)
  end
end
