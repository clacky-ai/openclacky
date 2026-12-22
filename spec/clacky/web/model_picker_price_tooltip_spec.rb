# frozen_string_literal: true

RSpec.describe "Model picker price tooltip" do
  let(:web_dir) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:picker)  { File.read(File.join(web_dir, "components/model-picker.js")) }
  let(:i18n)    { File.read(File.join(web_dir, "i18n.js")) }

  it "labels third-party lanes as non-official even without a promo" do
    expect(picker).to include("/^(?:oc-|abs-claude-)/.test(name)")
    expect(picker).to include('"sib.price.tip.channel"')
    expect(i18n.scan('"sib.price.tip.channel"').size).to eq(2)
  end

  it "does not render limited-time free UI" do
    expect(picker).not_to include("sib.price.tip.free")
    expect(picker).not_to include("sib.free.tag")
    expect(i18n).not_to include('"sib.price.tip.free"')
    expect(i18n).not_to include('"sib.free.tag"')
  end
end
