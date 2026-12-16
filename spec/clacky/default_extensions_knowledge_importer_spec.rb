# frozen_string_literal: true

require "spec_helper"
require "tempfile"

require File.join(
  File.expand_path("../../lib/clacky/default_extensions/knowledge", __dir__),
  "lib/importer"
)

RSpec.describe Clacky::Knowledge::Importer do
  # read_file only hands the store to markdown / txt imports; the document
  # path never touches it, so a double is enough here.
  let(:importer) { described_class.new(double("store")) }
  let(:pdf) do
    file = Tempfile.new(["upload", ".pdf"])
    file.write("%PDF-1.4")
    file.flush
    file
  end

  before { allow(Clacky::Utils::ParserManager).to receive(:setup!) }
  after { pdf.close! }

  def stub_parser(text:, body:)
    allow(Clacky::Utils::ParserManager).to receive(:parse).and_return(
      success: true, text: text, body: body, error: nil, parser_path: nil
    )
  end

  describe "#read_file" do
    it "saves the document body without the parser's notice to the agent" do
      stub_parser(
        text: "第一页的正文\n\n--- Notice ---\n\nAll 2 pages are scanned images.\n\n  pdftoppm -r 150 ...",
        body: "第一页的正文"
      )

      fields = importer.read_file(pdf.path, filename: "报告.pdf")

      expect(fields[:body]).to eq("第一页的正文")
      expect(fields[:body]).not_to include("Notice")
      expect(fields[:body]).not_to include("pdftoppm")
      expect(fields[:parsed]).to be true
    end

    it "keeps the page markers out of the body" do
      stub_parser(text: "x", body: "--- Page 1 ---\n\n第一页\n\n--- Page 2 ---\n\n第二页")

      expect(importer.read_file(pdf.path, filename: "报告.pdf")[:body])
        .to eq("第一页\n\n第二页")
    end

    it "rejects a scanned PDF that has no text layer" do
      stub_parser(
        text: "--- Notice ---\n\nAll 3 pages are scanned images with no text layer.",
        body: ""
      )

      expect { importer.read_file(pdf.path, filename: "扫描件.pdf") }
        .to raise_error(Clacky::Knowledge::Importer::ImportError, /no text found/)
    end

    it "surfaces a parser failure" do
      allow(Clacky::Utils::ParserManager).to receive(:parse).and_return(
        success: false, text: nil, body: nil, error: "pdftotext failed", parser_path: nil
      )

      expect { importer.read_file(pdf.path, filename: "报告.pdf") }
        .to raise_error(Clacky::Knowledge::Importer::ImportError, /parse failed: pdftotext failed/)
    end
  end
end
