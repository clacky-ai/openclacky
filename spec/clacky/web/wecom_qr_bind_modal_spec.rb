# frozen_string_literal: true

RSpec.describe "WeCom QR bind modal UI" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:view)   { File.read(File.join(web_dir, "features/channels/view.js")) }
  let(:store)  { File.read(File.join(web_dir, "features/channels/store.js")) }
  let(:styles) { File.read(File.join(web_dir, "app.css")) }
  let(:i18n)   { File.read(File.join(web_dir, "i18n.js")) }

  it "routes the WeCom setup entries through the shared QR modal" do
    expect(view).to include('if (platform === "qq" || platform === "wecom") _openQrBind(null, platform);')
    expect(view).to include('else if (platform === "qq" || platform === "wecom") _openQrBind(instanceId, platform);')
    expect(view).to include('return _openQrBind(_nextInstanceId(platform), platform);')
  end

  it "renders the WeCom auth URL with the bundled qrcode library" do
    expect(view).to include('id="qq-qr-code"')
    expect(view).to include("qr.createSvgTag({")
    expect(styles).to include(".qq-qr-code {")
  end

  it "frames the QR code in a card and omits the phone-only open link" do
    expect(view).to include('class="qq-qr-code-card"')
    expect(view).to include("${flow.leadAction(task)}")
    wecom_flow = view[/^    wecom: \{\n      titleKey.*?^    \},/m]
    expect(wecom_flow).to include('id="qq-qr-manual"')
    expect(wecom_flow).not_to include("qq-qr-open")
    expect(view.scan('id="qq-qr-copy"').size).to eq(1)
    expect(styles).to include(".qq-qr-code-card {")
    %w[cardTitle cardNote].each do |key|
      expect(i18n.scan(%("channels.wecom.qr.#{key}":)).size).to eq(2)
    end
  end

  it "offers a manual setup fallback inside the modal" do
    expect(view).to include('id="qq-qr-manual"')
    expect(view).to include("_openSetup(platform);")
  end

  it "calls the platform-scoped QR endpoints" do
    expect(store).to include("/api/channels/${platform}/qr/start")
    expect(store).to include("/api/channels/${platform}/qr/poll")
  end

  it "defines WeCom QR copy in both languages" do
    %w[title hint waiting success successDesc done expired sessionExpired manual startFailed].each do |key|
      expect(i18n.scan(%("channels.wecom.qr.#{key}":)).size).to eq(2)
    end
  end
end
