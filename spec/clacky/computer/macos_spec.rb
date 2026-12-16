# frozen_string_literal: true

require "spec_helper"
require "fiddle"
require "fileutils"
require "tmpdir"

# The backend binds Apple frameworks through Fiddle at load time, which only
# exists on macOS — the Linux CI matrix cannot load the file at all.
if RUBY_PLATFORM.include?("darwin")
  require File.expand_path(
    "../../../lib/clacky/default_extensions/computer-use/lib/computer/macos", __dir__
  )

  RSpec.describe Clacky::Computer::MacOS do
    subject(:backend) { described_class.new }

    let(:ok_status) { instance_double(Process::Status, success?: true) }
    let(:failed_status) { instance_double(Process::Status, success?: false) }

    def window(owner:, pid:, layer: 0, width: 900, height: 600)
      { owner: owner, pid: pid, layer: layer, width: width, height: height,
        x: 0, y: 0, number: 1, name: owner }
    end

    def plist_doc(body)
      <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">#{body}</plist>
      XML
    end

    def plist_xml(pairs)
      body = pairs.map { |key, value| "<key>#{key}</key><string>#{value}</string>" }.join
      plist_doc("<dict>#{body}</dict>")
    end

    describe "#activate" do
      it "reopens a running app named by its localized owner through the bundle path" do
        allow(backend).to receive(:window_entries).and_return([window(owner: "微信", pid: 4242)])
        allow(backend).to receive(:bundle_path).with(4242).and_return("/Applications/WeChat.app")
        allow(backend).to receive(:frontmost_window_entry).and_return(window(owner: "微信", pid: 4242))
        expect(backend).not_to receive(:sleep)

        expect(Open3).to receive(:capture3).with("/usr/bin/open", "/Applications/WeChat.app")
          .and_return(["", "", ok_status])
        expect(Open3).not_to receive(:capture3).with("/usr/bin/open", "-a", "微信")

        expect(backend.activate("微信", wait: 2)).to eq([true, "微信", "微信"])
      end

      it "falls back to open -a when the pid has no bundle" do
        allow(backend).to receive(:window_entries).and_return([window(owner: "tool", pid: 77)])
        allow(backend).to receive(:bundle_path).with(77).and_return(nil)
        allow(backend).to receive(:frontmost_window_entry).and_return(window(owner: "tool", pid: 77))

        expect(Open3).to receive(:capture3).with("/usr/bin/open", "-a", "tool")
          .and_return(["", "", ok_status])

        expect(backend.activate("tool", wait: 2)).to eq([true, "tool", "tool"])
      end

      it "resolves a bundle name to the localized owner it fronts" do
        allow(backend).to receive(:window_entries).and_return([window(owner: "微信", pid: 4242)])
        allow(backend).to receive(:bundle_path).with(4242).and_return("/Applications/WeChat.app")
        allow(backend).to receive(:frontmost_window_entry).and_return(window(owner: "微信", pid: 4242))
        allow(Open3).to receive(:capture3).with("/usr/bin/pgrep", "-x", "WeChat")
          .and_return(["4242\n", "", ok_status])
        expect(Open3).to receive(:capture3).with("/usr/bin/open", "/Applications/WeChat.app")
          .and_return(["", "", ok_status])
        expect(backend).not_to receive(:sleep)

        expect(backend.activate("WeChat", wait: 5)).to eq([true, "微信", "微信"])
      end

      it "opens a stopped app by its localized name through the installed bundle" do
        allow(backend).to receive(:window_entries).and_return([])
        allow(Open3).to receive(:capture3).with("/usr/bin/pgrep", "-x", "微信")
          .and_return(["", "", failed_status])
        allow(backend).to receive(:lookup_installed_app).with("微信")
          .and_return({ path: "/Applications/WeChat.app" })
        allow(backend).to receive(:frontmost_window_entry).and_return(window(owner: "微信", pid: 4242))
        expect(Open3).to receive(:capture3).with("/usr/bin/open", "/Applications/WeChat.app")
          .and_return(["", "", ok_status])
        expect(backend).not_to receive(:sleep)

        expect(backend.activate("微信", wait: 2)).to eq([true, "微信", nil])
      end

      it "picks up the pid and owner of an app it has just launched" do
        allow(backend).to receive(:window_entries).and_return([], [window(owner: "计算器", pid: 77)])
        allow(backend).to receive(:bundle_path).and_return(nil)
        allow(backend).to receive(:lookup_installed_app).and_return(nil)
        allow(Open3).to receive(:capture3).with("/usr/bin/pgrep", "-x", "Calculator")
          .and_return(["", "", failed_status], ["77\n", "", ok_status])
        expect(Open3).to receive(:capture3).with("/usr/bin/open", "-a", "Calculator")
          .and_return(["", "", ok_status])

        expect(backend.activate("Calculator", wait: 2)).to eq([true, "计算器", "计算器"])
      end

      it "matches the front window by pid even when its owner string differs" do
        allow(backend).to receive(:window_entries).and_return([window(owner: "微信", pid: 4242)])
        allow(backend).to receive(:bundle_path).with(4242).and_return("/Applications/WeChat.app")
        allow(backend).to receive(:frontmost_window_entry).and_return(window(owner: "WX Helper", pid: 4242))
        expect(Open3).to receive(:capture3).with("/usr/bin/open", "/Applications/WeChat.app")
          .and_return(["", "", ok_status])

        expect(backend.activate("微信", wait: 2)).to eq([true, "WX Helper", "微信"])
      end

      it "rejects an ambiguous installed name without opening anything" do
        allow(backend).to receive(:window_entries).and_return([])
        allow(Open3).to receive(:capture3).with("/usr/bin/pgrep", "-x", "Photo")
          .and_return(["", "", failed_status])
        allow(backend).to receive(:lookup_installed_app).with("Photo")
          .and_return({ error: "2 installed applications match \"Photo\": Photo Booth, Photos" })
        expect(Open3).not_to receive(:capture3).with("/usr/bin/open", anything)

        expect(backend.activate("Photo", wait: 1))
          .to eq([false, "2 installed applications match \"Photo\": Photo Booth, Photos", nil])
      end

      it "refuses an app it cannot find" do
        allow(backend).to receive(:window_entries).and_return([])
        allow(backend).to receive(:lookup_installed_app).with("Nope").and_return(nil)
        allow(Open3).to receive(:capture3).with("/usr/bin/pgrep", "-x", "Nope")
          .and_return(["", "", failed_status])
        expect(Open3).to receive(:capture3).with("/usr/bin/open", "-a", "Nope")
          .and_return(["", "Unable to find application named 'Nope'", failed_status])

        expect(backend.activate("Nope", wait: 1))
          .to eq([false, "Unable to find application named 'Nope'", nil])
      end
    end

    describe "#lookup_installed_app" do
      let(:index) do
        [
          { path: "/Applications/WeChat.app", names: ["WeChat", "微信"] },
          { path: "/Applications/企业微信.app", names: ["企业微信"] },
          { path: "/Applications/WeChat Work.app", names: ["WeChat Work"] },
          { path: "/Applications/WeChat Workbench.app", names: ["WeChat Workbench"] }
        ]
      end

      before { allow(backend).to receive(:installed_app_index).and_return(index) }

      it "matches a localized display name exactly" do
        expect(backend.send(:lookup_installed_app, "微信")).to eq({ path: "/Applications/WeChat.app" })
      end

      it "matches a bundle name and ignores a .app suffix" do
        expect(backend.send(:lookup_installed_app, "wechat.app")).to eq({ path: "/Applications/WeChat.app" })
      end

      it "accepts a unique partial name" do
        expect(backend.send(:lookup_installed_app, "企业")).to eq({ path: "/Applications/企业微信.app" })
      end

      it "reports every candidate when several apps match" do
        result = backend.send(:lookup_installed_app, "chat work")
        expect(result[:error]).to include("WeChat Work.app", "WeChat Workbench.app",
                                          "pass a bundle name or a full path")
      end

      it "returns nil when nothing matches" do
        expect(backend.send(:lookup_installed_app, "No Such App")).to be_nil
      end

      it "passes an existing absolute path straight through" do
        Dir.mktmpdir do |dir|
          expect(backend.send(:lookup_installed_app, dir)).to eq({ path: dir })
        end
      end
    end

    describe "#app_names" do
      around do |example|
        Dir.mktmpdir do |dir|
          @tmp = dir
          example.run
        end
      end

      it "collects base names and localized .lproj names" do
        app = File.join(@tmp, "WeChat.app")
        FileUtils.mkdir_p(File.join(app, "Contents", "Resources", "zh-Hans.lproj"))
        File.write(File.join(app, "Contents", "Info.plist"),
                   plist_xml("CFBundleDisplayName" => "WeChat", "CFBundleName" => "WeChat"))
        File.write(File.join(app, "Contents", "Resources", "zh-Hans.lproj", "InfoPlist.strings"),
                   "\"CFBundleDisplayName\" = \"微信\";\n\"CFBundleName\" = \"微信\";\n")
        allow(backend).to receive(:preferred_locales).and_return(["zh-Hans"])

        expect(backend.send(:app_names, app)).to eq(["WeChat", "微信"])
      end

      it "collects localized names from InfoPlist.loctable" do
        app = File.join(@tmp, "Calculator.app")
        FileUtils.mkdir_p(File.join(app, "Contents", "Resources"))
        File.write(File.join(app, "Contents", "Info.plist"),
                   plist_xml("CFBundleDisplayName" => "Calculator", "CFBundleName" => "Calculator"))
        File.write(File.join(app, "Contents", "Resources", "InfoPlist.loctable"),
                   plist_doc("<dict><key>zh_CN</key><dict>" \
                             "<key>CFBundleDisplayName</key><string>计算器</string>" \
                             "<key>CFBundleName</key><string>计算器</string></dict></dict>"))
        allow(backend).to receive(:preferred_locales).and_return(["zh-Hans"])

        expect(backend.send(:app_names, app)).to include("Calculator", "计算器")
      end

      it "falls back to the file name when the bundle has no Info.plist" do
        app = File.join(@tmp, "Bare.app")
        FileUtils.mkdir_p(app)
        allow(backend).to receive(:preferred_locales).and_return([])

        expect(backend.send(:app_names, app)).to eq(["Bare"])
      end
    end

    describe "#app_paths_in" do
      it "finds bundles at the root and below, skipping hidden and nested app internals" do
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, "Top.app", "Contents", "Frameworks", "Helper.app"))
          FileUtils.mkdir_p(File.join(dir, "Utilities", "Inner.app"))
          FileUtils.mkdir_p(File.join(dir, ".Hidden.app"))

          found = backend.send(:app_paths_in, dir).map { |path| File.basename(path) }
          expect(found).to contain_exactly("Top.app", "Inner.app")
        end
      end
    end

    describe "#locale_candidates" do
      it "expands a region-tagged language into the .lproj names macOS writes" do
        expect(backend.send(:locale_candidates, "zh-Hans-CN"))
          .to eq(["zh-Hans-CN", "zh-Hans", "zh", "zh_Hans"])
      end
    end

    describe "#plist_extract" do
      it "returns the parsed value of one key" do
        Dir.mktmpdir do |dir|
          file = File.join(dir, "prefs.plist")
          File.write(file, plist_doc("<dict><key>AppleLanguages</key>" \
                                     "<array><string>zh-Hans-CN</string></array></dict>"))

          expect(backend.send(:plist_extract, file, "AppleLanguages")).to eq(["zh-Hans-CN"])
        end
      end

      it "falls back to the raw value for a scalar key" do
        Dir.mktmpdir do |dir|
          file = File.join(dir, "prefs.plist")
          File.write(file, plist_xml("AppleLocale" => "zh_CN"))

          expect(backend.send(:plist_extract, file, "AppleLocale")).to eq("zh_CN")
        end
      end

      it "returns nil for a missing file" do
        expect(backend.send(:plist_extract, "/nonexistent.plist", "AppleLanguages")).to be_nil
      end
    end

    describe "#app_pid" do
      it "names what is missing" do
        allow(backend).to receive(:window_entries).and_return([])
        allow(Open3).to receive(:capture3).with("/usr/bin/pgrep", "-x", "Safari")
          .and_return(["", "", failed_status])

        expect { backend.app_pid("Safari") }.to raise_error(ArgumentError, /no running app named "Safari"/)
      end
    end

    describe "#bundle_path" do
      it "cuts the .app bundle out of the executable path" do
        path = "/Applications/WeChat.app/Contents/MacOS/WeChat"
        allow(Clacky::Computer::MacOS::API).to receive(:proc_pidpath) do |_pid, buffer, _size|
          buffer[0, path.bytesize] = path
          path.bytesize
        end

        expect(backend.send(:bundle_path, 4242)).to eq("/Applications/WeChat.app")
      end

      it "returns nil for a process without a bundle" do
        allow(Clacky::Computer::MacOS::API).to receive(:proc_pidpath).and_return(0)

        expect(backend.send(:bundle_path, 4242)).to be_nil
      end
    end
  end
end
