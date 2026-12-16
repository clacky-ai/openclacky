#!/usr/bin/env ruby
# frozen_string_literal: true
#
# Clacky PDF Parser — CLI interface
#
# Usage:
#   ruby pdf_parser.rb <file_path>
#
# Output:
#   stdout — extracted text content (UTF-8)
#   stderr — error / progress messages
#   exit 0 — success
#   exit 1 — hard failure (file unreadable, pdftotext missing, etc.)
#
# Strategy
# --------
# PDF pages naturally fall into two kinds: pages with a real text layer,
# and scanned-image pages. The right tool is a per-page property, not a
# document-level one. So:
#
#   1. Run pdftotext once over the whole file (`-layout`), split by `\f`.
#   2. Pages with enough bytes → emit text directly.
#   3. Pages below threshold → list page numbers in a Notice section
#      with a shell command template the agent can run on demand to
#      render a specific page to PNG, then file_reader that PNG.
#
# The parser does NOT pre-render images. Most weak pages will never be
# read (the answer is often already in the text-layer pages). Rendering
# all of them up front is wasteful — 55 pages takes ~14s and most goes
# to waste. The agent decides when (and which page) to OCR based on the
# user's actual question.
#
# The Notice is written for the agent, not for the reader: ParserManager
# splits stdout into the document body and this notice, and anything shown
# to a person (a knowledge-base entry) keeps only the body.
#
# VERSION: 9

require "open3"

MIN_PAGE_BYTES = 20

def die(msg)
  warn msg
  exit 1
end

def pdftotext_pages(path)
  stdout, stderr, status = Open3.capture3(
    "pdftotext", "-layout", "-enc", "UTF-8", path, "-"
  )
  unless status.success?
    warn "pdftotext failed: #{stderr.strip}"
    return nil
  end
  pages = stdout.split("\f", -1)
  pages.pop if pages.last && pages.last.strip.empty?
  pages.map(&:strip)
rescue Errno::ENOENT
  warn "pdftotext not found. Install poppler (`brew install poppler` / `apt install poppler-utils`)."
  nil
end

def compress_ranges(numbers)
  numbers.chunk_while { |a, b| b == a + 1 }.map do |run|
    run.size > 2 ? "#{run.first}-#{run.last}" : run.join(", ")
  end.join(", ")
end

def main(argv)
  die "Usage: pdf_parser.rb <file_path>" if argv.empty?
  path = argv[0]
  die "File not found: #{path}" unless File.file?(path)

  pages = pdftotext_pages(path)
  die "Could not extract text from PDF." if pages.nil?

  weak = []
  body_chunks = []
  pages.each_with_index do |text, idx|
    n = idx + 1
    if text.bytesize >= MIN_PAGE_BYTES
      body_chunks << "--- Page #{n} ---\n\n#{text}"
    else
      body_chunks << "--- Page #{n} ---\n\n[no extractable text layer]"
      weak << n
    end
  end

  # A fully-scanned book has no document text at all, so no placeholder is
  # emitted for it: the Notice below already says every page is an image, and
  # a placeholder would be the whole body a reader gets to see.
  fully_scanned = !pages.empty? && weak.size == pages.size
  output = fully_scanned ? +"" : body_chunks.join("\n\n")

  if weak.any?
    abs_path = File.expand_path(path)
    ocr_script = File.join(File.dirname(File.expand_path(__FILE__)), "deepseek_ocr.rb")
    notice = +"--- Notice ---\n\n"
    if fully_scanned
      notice << "All #{pages.size} pages are scanned images with no text layer.\n\n"
    else
      notice << "#{weak.size} of #{pages.size} pages have no extractable text "
      notice << "layer (likely scanned images).\n"
      notice << "Pages without text: #{compress_ranges(weak)}\n\n"
    end
    notice << "If only a few pages are needed, render one to PNG and read it "
    notice << "with file_reader (transcribed by the vision pipeline):\n\n"
    notice << "  pdftoppm -r 150 -f <N> -l <N> -png -singlefile "
    notice << "#{abs_path.inspect} /tmp/clacky-pdf-page-<N>\n"
    notice << "  # produces /tmp/clacky-pdf-page-<N>.png\n\n"
    notice << "If many pages are needed, send the whole file to a cloud OCR "
    notice << "engine instead (DeepSeek, about 1.5 CNY per 1000 pages, strong "
    notice << "on Chinese scans and vertical typesetting):\n\n"
    notice << "  ruby #{ocr_script.inspect} #{abs_path.inspect} /tmp/ocr.md\n"
    notice << "  # then file_reader /tmp/ocr.md\n\n"
    notice << "That runs at roughly 0.2s per page but gives up past a 180s "
    notice << "wall clock with no resumption, so split books over ~400 pages "
    notice << "(or over 45 MB) first. Pages whose layout is too dense — "
    notice << "wide tables, phonetic charts — come back marked "
    notice << "\"(unreadable table)\"; render those individually if needed.\n\n"
    unless fully_scanned
      notice << "If the user's question is already answered by the extracted "
      notice << "text above, skip OCR entirely.\n"
    end
    output << (output.empty? ? notice : "\n\n#{notice}")
  end

  $stdout.write(output)
  $stdout.write("\n") unless output.end_with?("\n")
  exit 0
end

main(ARGV) if __FILE__ == $PROGRAM_NAME
