#!/usr/bin/env ruby
# frozen_string_literal: true
#
# DeepSeek OCR — upload a whole document once, get every page back as text.
#
# Usage:
#   ruby deepseek_ocr.rb <file_path>            # text to stdout
#   ruby deepseek_ocr.rb <file_path> <out_file> # text to a file
#
# stdout carries only the page text (so `> out.md` works); progress and
# errors go to stderr.
#
# Why this exists
# ---------------
# pdftotext only reads embedded text layers. Scanned books have none, so
# pdf_parser.rb emits a Notice asking the agent to render pages to PNG one
# at a time. That works for a handful of pages but not for a 300-page book.
# DeepSeek's OCR endpoint takes the whole file in one multipart request and
# returns per-page text, billed per page (1.5 CNY per 1000 pages).
#
# Upstream limits that shape this script
# --------------------------------------
#   - 180s hard wall clock per request, no resumption. A request that
#     exceeds it fails and the whole upload is wasted, so page count is
#     checked up front instead of discovering the timeout after paying.
#   - 100 MiB body limit.
#   - 1000 page limit, but 180s binds first.
#
# Credentials come from ~/.clacky/config.yml — the file the agent itself
# reads. The provider marked `type: "default"` is the one the session runs
# on, so OCR rides that key and no separate credential store exists. Only
# DeepSeek-hosted base URLs (the openclacky gateway or api.deepseek.com) can
# serve /v1/tools/ocr; any other default provider is rejected loudly rather
# than silently billed to a different key.
#
# VERSION: 4

require "json"
require "net/http"
require "open3"
require "securerandom"
require "yaml"

OCR_HOST        = "api.deepseek.com"
GATEWAY_HOST    = "openclacky.com"
OCR_PATH        = "/v1/tools/ocr"
CONFIG_PATH     = File.expand_path("~/.clacky/config.yml")
RMB_PER_K_PAGE  = 1.5
# Upstream advertises 100 MiB, but its own edge answers 413 past ~50 MiB
# (45 MiB passes, 50 MiB does not via either the gateway or api.deepseek.com
# directly). Reject locally instead of uploading bytes that are sure to be
# thrown away.
MAX_BYTES       = 45 * 1024 * 1024
READ_TIMEOUT    = 240
# Measured: 111 pages in 21.9s including a 7.7 MB upload (~0.2s/page).
# The 180s wall leaves room for ~800 pages, but dense table pages burn far
# more time than prose, so 400 keeps a 2x margin. With MAX_BYTES the
# estimate stays below ~90s, so no pre-upload timeout warning is needed.
MAX_PAGES       = 400
# Measured through the gateway: OCR costs ~0.1-0.2s per page and upload
# costs ~0.25s per MB on a 32 Mbps uplink. Pages dominate the wall clock,
# so the per-page term leads and the upload term stays small.
SECONDS_PER_PAGE = 0.2
SECONDS_PER_MB   = 0.25
# Upstream renders a table whose column count it cannot parse as
# <th>Col1</th>...<th>Col1148</th>, and on other dense layouts it falls into
# repeating a glyph pair until the token budget runs out ("n m n m …",
# "二二二…", "6. 6. …"). Both carry no real text.
COL_NOISE_LIMIT = 20

def die(message)
  warn message
  exit 1
end

# Picks the OCR endpoint from the provider the session runs on. config.yml
# marks exactly one provider as `type: "default"`, which is the only field
# expressing "the model in use" — so it is read directly instead of scanning
# the list by hostname. Returns {"error" => ...} when that provider cannot
# serve OCR, leaving the message to the caller.
def resolve_provider(config)
  models = config.is_a?(Hash) ? Array(config["models"]) : []
  default = models.find { |m| m.is_a?(Hash) && m["type"] == "default" }
  if default.nil?
    return { "error" => "No provider is marked type: \"default\" in #{CONFIG_PATH}." }
  end

  api_key = default["api_key"].to_s.strip
  if api_key.empty?
    return { "error" => "The default provider has no api_key in #{CONFIG_PATH}." }
  end

  base_url = default["base_url"].to_s.strip
  unless base_url.include?(GATEWAY_HOST) || base_url.include?(OCR_HOST)
    return {
      "error" => "The default provider points at #{base_url}, which does not " \
                 "serve #{OCR_PATH}. OCR runs on #{GATEWAY_HOST} or #{OCR_HOST} " \
                 "only — switch the default model to one of them."
    }
  end

  {
    "base_url" => base_url,
    "api_key" => api_key,
    "via" => base_url.include?(GATEWAY_HOST) ? "gateway" : "direct"
  }
end

# Reads the resolved endpoint, or exits with the reason it could not be read.
def provider_config
  config = begin
    YAML.load_file(CONFIG_PATH)
  rescue StandardError
    {}
  end

  resolved = resolve_provider(config)
  die resolved["error"] if resolved["error"]
  resolved
end

# Builds the OCR URI from a provider base URL, tolerating a trailing /v1 —
# both api.deepseek.com and api.openclacky.com serve /v1/tools/ocr.
def ocr_uri(base_url)
  root = base_url.to_s.strip.chomp("/")
  root = "https://#{root}" unless root =~ %r{\Ahttps?://}
  root = root.sub(%r{/v1\z}, "")
  URI("#{root}#{OCR_PATH}")
end

def pdf_page_count(path)
  return nil unless File.extname(path).downcase == ".pdf"

  output, status = Open3.capture2e("pdfinfo", path)
  return nil unless status.success?

  output[/^Pages:\s+(\d+)/, 1]&.to_i
rescue Errno::ENOENT
  nil
end

def multipart_body(file_path, fields)
  boundary = "----ClackyOCR#{SecureRandom.hex(16)}"
  body = +"".b

  fields.each do |name, value|
    body << "--#{boundary}\r\n".b
    body << "Content-Disposition: form-data; name=\"#{name}\"\r\n\r\n".b
    body << "#{value}\r\n".b
  end

  body << "--#{boundary}\r\n".b
  body << "Content-Disposition: form-data; name=\"file\"; " \
          "filename=\"#{File.basename(file_path)}\"\r\n".b
  body << "Content-Type: application/octet-stream\r\n\r\n".b
  body << File.binread(file_path)
  body << "\r\n--#{boundary}--\r\n".b

  [body, "multipart/form-data; boundary=#{boundary}"]
end

def post_file(config, path)
  body, content_type = multipart_body(path, "purpose" => "text_recognition")
  uri = ocr_uri(config["base_url"])

  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = uri.scheme == "https"
  http.open_timeout = 30
  http.read_timeout = READ_TIMEOUT
  http.write_timeout = 120

  request = Net::HTTP::Post.new(uri.request_uri)
  request["Authorization"] = "Bearer #{config["api_key"]}"
  request["Content-Type"] = content_type
  request.body = body
  http.request(request)
end

# Uploads the scan to the resolved endpoint.
def post_ocr(path, config = provider_config)
  warn "Uploading for OCR via the #{config["via"]} (#{ocr_uri(config["base_url"]).host})..."
  post_file(config, path)
end

def error_message(response)
  JSON.parse(response.body).dig("error", "message")
rescue StandardError
  response.body.to_s[0, 300]
end

# True when the model gave up on the page. Whitespace is stripped first so
# spaced-out repeats ("n m n m", "地 地 地") are caught the same way as dense
# ones, and a run has to cover most of the page — a short repeated tail is
# normal prose punctuation, not a failure.
def unusable?(text)
  return true if text.scan(/Col\d+/).size > COL_NOISE_LIMIT

  compact = text.gsub(/\s+/, "")
  return false if compact.size < 200

  run = compact.match(/(.{1,2}?)\1{19,}/)
  !run.nil? && run[0].size > compact.size * 0.5
end

def page_texts(payload)
  Array(payload["pages"]).map do |page|
    text = page["text"].to_s.strip
    index = page["index"].to_i + 1
    truncated = page["finish_reason"] == "length"

    next nil if text.empty?

    if unusable?(text)
      next "--- Page #{index} --- (unreadable table)\n\n" \
           "[layout too dense to transcribe — render this page to PNG and " \
           "read it with file_reader if its content is needed]"
    end

    marker = truncated ? " (truncated)" : ""
    "--- Page #{index} ---#{marker}\n\n#{text}"
  end.compact
end

# Rough wall-clock estimate for the OCR request. OCR costs ~0.2s per page
# and upload adds ~0.25s per MB; non-PDF inputs have no page count and only
# pay the upload term.
def estimate_seconds(size, pages)
  megabytes = size / 1024.0 / 1024
  (pages.to_i * SECONDS_PER_PAGE + megabytes * SECONDS_PER_MB).ceil
end

def main(argv)
  die "Usage: deepseek_ocr.rb <file_path> [output_file]" if argv.empty?

  path = argv[0]
  out_path = argv[1]
  die "File not found: #{path}" unless File.file?(path)

  size = File.size(path)
  die "File is #{(size / 1024.0 / 1024).round(1)} MB, over the 45 MB limit." if size > MAX_BYTES

  pages = pdf_page_count(path)
  if pages && pages > MAX_PAGES
    die "#{pages} pages exceeds the #{MAX_PAGES}-page cap — the OCR request " \
        "has a 180s wall clock that cannot be resumed, so split the PDF first " \
        "(e.g. `qpdf --pages . 1-200 -- <in> <out1>.pdf`)."
  end

  megabytes = size / 1024.0 / 1024
  estimate = estimate_seconds(size, pages)
  warn "Checking #{File.basename(path)}... #{pages ? "#{pages} pages, " : ""}" \
       "#{megabytes.round(1)} MB, about #{estimate}s to go"

  started = Time.now
  config = provider_config
  response = post_ocr(path, config)

  if response.is_a?(Net::HTTPNotFound)
    die "#{ocr_uri(config["base_url"]).host} does not serve #{OCR_PATH} (404). " \
        "The gateway returns this until the OCR route is deployed there."
  end

  unless response.is_a?(Net::HTTPSuccess)
    die "OCR failed: HTTP #{response.code} — #{error_message(response)}"
  end

  payload = JSON.parse(response.body)
  chunks = page_texts(payload)

  die "OCR returned no text — the file may be blank or unreadable." if chunks.empty?

  total_pages = payload["page_count"] || chunks.size
  cost = total_pages.to_f * RMB_PER_K_PAGE / 1000
  elapsed = (Time.now - started).round(1)
  body = chunks.join("\n\n") + "\n"

  if out_path
    File.write(out_path, body)
    warn "Done: #{total_pages} pages in #{elapsed}s, ~#{format('%.3f', cost)} CNY"
    warn "Wrote #{out_path} (#{body.bytesize} bytes)"
  else
    warn "Done: #{total_pages} pages in #{elapsed}s, ~#{format('%.3f', cost)} CNY"
    $stdout.write(body)
  end
end

main(ARGV) if __FILE__ == $PROGRAM_NAME
