# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Latency signal tooltip i18n" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:sessions) { File.read(File.join(web_dir, "sessions.js")) }
  let(:i18n)     { File.read(File.join(web_dir, "i18n.js")) }

  let(:keys) do
    %w[
      sib.signal.tooltip
      sib.signal.ttft
      sib.signal.total
      sib.signal.tps
      sib.signal.tokens
      sib.signal.model
    ]
  end

  it "builds the tooltip from translation keys instead of literals" do
    expect(sessions).not_to include("Last LLM call — ")
    expect(sessions).not_to match(/`TTFT \$\{/)
    %w[ttft total tps tokens model].each do |part|
      expect(sessions).to include("I18n.t(\"sib.signal.#{part}\"")
    end
    expect(sessions).to include("I18n.t(\"sib.signal.tooltip\", { metrics: parts.join(\" · \") })")
  end

  it "defines every fragment in both language blocks" do
    keys.each do |key|
      expect(i18n.scan(%("#{key}")).size).to eq(2)
    end
  end

  it "interpolates with double braces only" do
    i18n.scan(/"sib\.signal\.\w+":\s+"([^"]*)"/).flatten.each do |value|
      value.scan(/\{(\w+)\}/).flatten.each do |name|
        expect(value).to include("{{#{name}}}")
      end
    end
  end
end
