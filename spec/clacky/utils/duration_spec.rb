# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Utils::Duration do
  describe ".format" do
    it "keeps plain seconds below a minute" do
      expect(described_class.format(45.2)).to eq("45.2s")
      expect(described_class.format(0)).to eq("0s")
      expect(described_class.format(12)).to eq("12s")
      expect(described_class.format(59.9)).to eq("59.9s")
    end

    it "switches to minutes at a minute" do
      expect(described_class.format(60)).to eq("1m")
      expect(described_class.format(90)).to eq("1m 30s")
      expect(described_class.format(1825.4)).to eq("30m 25s")
      expect(described_class.format(1825.5)).to eq("30m 26s")
      expect(described_class.format(3599)).to eq("59m 59s")
    end

    it "switches to hours at an hour" do
      expect(described_class.format(3600)).to eq("1h")
      expect(described_class.format(7325)).to eq("2h 2m")
      expect(described_class.format(7500)).to eq("2h 5m")
    end

    it "rounds before picking the unit" do
      expect(described_class.format(59.96)).to eq("1m")
      expect(described_class.format(3599.7)).to eq("1h")
    end

    it "honours the decimals option and drops a zero fraction" do
      expect(described_class.format(12.4, decimals: 0)).to eq("12s")
      expect(described_class.format(12.6, decimals: 0)).to eq("13s")
      expect(described_class.format(12.0, decimals: 1)).to eq("12s")
      expect(described_class.format(12.04, decimals: 2)).to eq("12.04s")
    end

    it "clamps negative and missing values" do
      expect(described_class.format(-5)).to eq("0s")
      expect(described_class.format(nil)).to eq("")
    end
  end
end
