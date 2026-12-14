# frozen_string_literal: true

# The new-session model popover and the session info-bar dropdown render the
# same component, so they must also wear the same skin and offer the same
# reasoning card. These specs pin the wiring that keeps them from drifting
# apart again (each used to own a separate CSS container and a shorter list of
# populate() options).
RSpec.describe "Web model picker parity" do
  let(:root) { File.expand_path("../../../lib/clacky/web", __dir__) }
  let(:view)  { File.read(File.join(root, "features/new-session/view.js")) }
  let(:store) { File.read(File.join(root, "features/new-session/store.js")) }
  let(:css)   { File.read(File.join(root, "app.css")) }

  it "dresses the new-session popover with the dropdown skin" do
    expect(view).to include('"ns-ctx-popover--model"')
    expect(css).to match(/\.sib-model-dropdown,\s*\.ns-ctx-popover--model \{/)
  end

  it "hands the reasoning slot to the picker with stops from the selected row" do
    expect(view).to match(/reasoning: _newReasoningOpts\(models, currentId\)/)
    expect(view).to match(/levels: \(row && row\.reasoning_levels\) \|\| \[\]/)
  end

  it "remembers the chosen stop on the draft" do
    expect(store).to include("reasoningEffort:")
    expect(store).to include("payload.reasoning_effort = adv.reasoningEffort")
  end

  it "snaps the draft stop onto the new model's stops when the model changes" do
    expect(view).to match(/levels\[ModelPicker\.reasoningIndex\(levels, eff\)\]/)
    expect(File.read(File.join(root, "components/model-picker.js"))).to match(/^\s{4}reasoningIndex,$/)
  end

  it "keeps the auto intent out of the nearest-stop snap" do
    expect(view).to match(/eff !== "off" && levels\.length && levels\.indexOf\(eff\) < 0/)
  end

  # "off" is not one behaviour: some families switch thinking off, the rest send
  # nothing and leave the provider's default. The card has to say which one.
  it "passes the off meaning from the row into the picker" do
    expect(view).to match(/offMode: \(row && row\.reasoning_off\) \|\| "omit"/)
  end

  it "labels the off stop from that meaning instead of one fixed string" do
    picker = File.read(File.join(root, "components/model-picker.js"))
    expect(picker).to match(/offMode === "disable" \? _t\("sib\.reasoning\.offDisable"\)/)
    expect(picker).to match(/b\.textContent = _levelLabel\(lv, offMode, _t\)/)
  end

  it "spells out both readings in the copy" do
    i18n = File.read(File.join(root, "i18n.js"))
    expect(i18n).to include('"sib.reasoning.offDisable":     "Off"')
    expect(i18n).to include('"sib.reasoning.offDisable":     "关闭"')
    expect(i18n).to include('"sib.reasoning.off":       "Default"')
    expect(i18n).to include('"sib.reasoning.off":       "默认"')
  end

  # The session page pins a variant under the card; the draft page has no
  # session yet, so the pick rides the create request instead.
  it "offers every row's variant switcher from the draft popover" do
    expect(view).to include("const subInfo = currentRow")
    expect(view).to match(/onSwitchSubModel: \(name\) => _applyModelChoice\(/)
    expect(view).to match(/onSwitchRowSubModel: \(m, name\) => _applyModelChoice\(m, name\)/)
  end

  it "drops the pinned variant when the card changes" do
    expect(view).to match(/onSelect: \(m\) => _applyModelChoice\(m, ""\)/)
  end

  it "remembers the pinned variant on the draft and sends it with the create" do
    expect(store).to include("subModel:")
    expect(store).to include("payload.sub_model = adv.subModel")
  end

  it "names the pinned variant on the model chip" do
    expect(view).to include("modelRaw = adv.subModel || found.model || found.id || modelId;")
  end

  it "keeps the variant panel clicks from dismissing the popover" do
    expect(view).to include('e.target.closest(".sib-submodel-panel")')
    expect(view).to include("ModelPicker.closeSubmodelPanel()")
  end
end
