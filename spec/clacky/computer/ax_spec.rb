# frozen_string_literal: true

require "spec_helper"
require File.expand_path(
  "../../../lib/clacky/default_extensions/computer-use/lib/computer/ax.rb", __dir__
)

RSpec.describe Clacky::Computer::AXTree do
  def node(role, **extra)
    { role: role }.merge(extra)
  end

  describe ".show?" do
    it "hides a quiet container that has nothing to say" do
      expect(described_class.show?(node("AXGroup"))).to be false
      expect(described_class.show?(node("AXScrollArea", title: ""))).to be false
    end

    it "keeps a quiet container once it carries a label, value or action" do
      expect(described_class.show?(node("AXGroup", title: "工具栏"))).to be true
      expect(described_class.show?(node("AXScrollArea", value: "3"))).to be true
      expect(described_class.show?(node("AXToolbar", actions: ["AXPress"]))).to be true
    end

    it "always keeps a role that is not quiet" do
      expect(described_class.show?(node("AXButton"))).to be true
      expect(described_class.show?(node("AXStaticText", value: "17"))).to be true
    end
  end

  describe ".flatten" do
    let(:tree) do
      node(
        "AXApplication",
        children: [
          node("AXWindow", title: "计算器", rect: [10, 20, 200, 300], children: [
            node("AXGroup", children: [
              node("AXButton", title: "7", rect: [10, 100, 40, 40])
            ]),
            node("AXStaticText", value: "17", rect: [10, 60, 200, 40])
          ])
        ]
      )
    end

    it "numbers printed nodes from 1 and drops the hidden parents from the depth" do
      nodes = described_class.flatten(tree)

      expect(nodes.map { |n| n[:id] }).to eq([1, 2, 3])
      expect(nodes.map { |n| n[:role] }).to eq(%w[AXWindow AXButton AXStaticText])
      expect(nodes.map { |n| n[:depth] }).to eq([0, 1, 1])
    end

    it "records the AXChildren index chain so a later process can walk back to the node" do
      nodes = described_class.flatten(tree)

      expect(nodes.map { |n| n[:path] }).to eq([[0], [0, 0, 0], [0, 1]])
    end

    it "drops the children key from the flattened nodes" do
      nodes = described_class.flatten(tree)

      expect(nodes.none? { |n| n.key?(:children) }).to be true
    end

    it "stops at max_depth" do
      window = node("AXWindow", title: "计算器", children: [node("AXStaticText", value: "17")])

      expect(described_class.flatten(window, max_depth: 0).map { |n| n[:role] }).to eq(["AXWindow"])
      expect(described_class.flatten(window, max_depth: 1).map { |n| n[:role] }).to eq(%w[AXWindow AXStaticText])
    end

    it "stops at max_elements" do
      nodes = described_class.flatten(tree, max_elements: 2)

      expect(nodes.length).to eq(2)
    end
  end

  describe ".index" do
    it "stores path, role, name and rect for every printed node" do
      nodes = described_class.flatten(
        node("AXApplication", children: [node("AXWindow", title: "演示", rect: [1, 2, 3, 4])])
      )
      entry = described_class.index(nodes)["1"]

      expect(entry["path"]).to eq([0])
      expect(entry["role"]).to eq("AXWindow")
      expect(entry["name"]).to eq("演示")
      expect(entry["rect"]).to eq([1, 2, 3, 4])
    end

    it "falls back to the description for icon-only controls" do
      nodes = described_class.flatten(
        node("AXWindow", title: "演示", children: [
          node("AXButton", title: "保存", description: "忽略"),
          node("AXButton", title: nil, description: "清除")
        ])
      )

      entries = described_class.index(nodes)

      expect(entries["2"]["name"]).to eq("保存")
      expect(entries["3"]["name"]).to eq("清除")
    end

    it "stores an empty string when the element has no label at all" do
      nodes = described_class.flatten(node("AXWindow", children: [node("AXTextArea")]))

      expect(described_class.index(nodes)["2"]["name"]).to eq("")
    end
  end

  describe ".render_node" do
    it "prints the role without its AX prefix, indented by depth" do
      line = described_class.render_node(node("AXButton", id: 4, depth: 2, title: "保存"))

      expect(line).to eq('    4 button "保存"')
    end

    it "lists value, description and placeholder under distinct keys" do
      line = described_class.render_node(
        node("AXTextField", id: 1, depth: 0, value: "草稿", description: "名称", placeholder: "输入名称")
      )

      expect(line).to eq('1 textfield value="草稿" desc="名称" hint="输入名称"')
    end

    it "adds a rounded frame, focus and disabled state" do
      line = described_class.render_node(
        node("AXButton", id: 3, depth: 0, title: "删除", rect: [316.4, 589.2, 48, 48], enabled: false, focused: true)
      )

      expect(line).to eq('3 button "删除" (316,589 48x48) focused disabled')
    end

    it "adds the action set when the tree was read with --actions" do
      line = described_class.render_node(node("AXButton", id: 2, depth: 0, title: "保存", actions: %w[AXPress AXConfirm]))

      expect(line).to eq('2 button "保存" {AXPress,AXConfirm}')
    end

    it "collapses whitespace and swaps double quotes so the label stays parseable" do
      line = described_class.render_node(node("AXButton", id: 1, depth: 0, title: "  保存\n  \"草稿\"  "))

      expect(line).to eq("1 button \"保存 '草稿'\"")
    end

    it "cuts long labels with an ellipsis" do
      line = described_class.render_node(node("AXButton", id: 1, depth: 0, title: "长" * 80))

      expect(line).to eq("1 button \"#{'长' * 60}…\"")
    end
  end

  describe ".render" do
    it "joins the rendered nodes with newlines" do
      nodes = [
        node("AXWindow", id: 1, depth: 0, title: "演示"),
        node("AXButton", id: 2, depth: 1, title: "保存")
      ]

      expect(described_class.render(nodes)).to eq("1 window \"演示\"\n  2 button \"保存\"")
    end
  end
end
