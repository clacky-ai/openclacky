# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "clacky/oauth"

RSpec.describe Clacky::OAuth::CredentialStore do
  let(:dir) { Dir.mktmpdir("clacky_oauth_store") }
  let(:store) { described_class.new(key: "kimi-code", dir: dir) }

  after { FileUtils.rm_rf(dir) }

  def path_for(store_instance)
    store_instance.path
  end

  it "returns nil when nothing was stored yet" do
    expect(store.load).to be_nil
    expect(store.exist?).to be(false)
  end

  it "round-trips a grant" do
    store.save("access_token" => "at-1", "refresh_token" => "rt-1")

    expect(store.load).to eq("access_token" => "at-1", "refresh_token" => "rt-1")
    expect(store.exist?).to be(true)
  end

  it "overwrites the previous grant instead of merging" do
    store.save("access_token" => "at-1", "refresh_token" => "rt-1")
    store.save("access_token" => "at-2")

    expect(store.load).to eq("access_token" => "at-2")
  end

  it "writes the file with 0600 permissions inside a 0700 directory" do
    store.save("access_token" => "at-1")

    expect(File.stat(path_for(store)).mode & 0o777).to eq(0o600)
    expect(File.stat(dir).mode & 0o777).to eq(0o700)
  end

  it "deletes the file and tolerates deleting it twice" do
    store.save("access_token" => "at-1")
    store.delete
    expect(store.exist?).to be(false)

    expect { store.delete }.not_to raise_error
  end

  it "raises instead of returning a half-parsed grant" do
    store.save("access_token" => "at-1")
    File.write(path_for(store), "{not json")

    expect { store.load }.to raise_error(Clacky::OAuth::CredentialStore::Error)
  end

  it "strips separators from the key so a nasty name cannot escape the directory" do
    evil = described_class.new(key: "../../etc/passwd", dir: dir)
    evil.save("access_token" => "at-1")

    expect(File.dirname(evil.path)).to eq(dir)
    expect(File.basename(evil.path)).not_to include("/")
  end

  it "keeps two keys that sanitize alike in separate files" do
    a = described_class.new(key: "a/b", dir: dir)
    b = described_class.new(key: "a:b", dir: dir)
    a.save("access_token" => "a")
    b.save("access_token" => "b")

    expect(a.path).not_to eq(b.path)
    expect(a.load).to eq("access_token" => "a")
    expect(b.load).to eq("access_token" => "b")
  end
end
