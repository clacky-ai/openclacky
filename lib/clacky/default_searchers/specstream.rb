#!/usr/bin/env ruby
# frozen_string_literal: true
# encoding: utf-8

#
# Clacky SpecStream Searcher — CLI interface
#
# Usage:
#   ruby specstream.rb "<query>" [max_results]
#
# Input:
#   ENV["CLACKY_SEARCH_KEY"] — SpecStream API key (set from ~/.clacky/search.yml)
#
# Output:
#   stdout — JSON array of {"title","url","snippet"}
#   stderr — error messages
#   exit 0 — success
#   exit 1 — failure
#
# Dependencies: none (stdlib only)
#
# Searches run on the fast tier (speed=fast). Remove that parameter in
# search_uri to use the default tier, which is slower and costs more.
#
# This file lives in ~/.clacky/searchers/ and can be modified by the user.
#
# VERSION: 1

require "net/http"
require "json"
require "uri"

API_URL     = "https://api.specstream.ai/v1/web-search"
TIMEOUT     = 20
MAX_RESULTS = 20

def fail_with(message)
  warn message
  exit 1
end

def search_uri(query, max_results, api_url = API_URL)
  uri = URI(api_url)
  uri.query = URI.encode_www_form(q: query, num: max_results.clamp(1, MAX_RESULTS), speed: "fast")
  uri
end

def fetch(uri, api_key)
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = uri.scheme == "https"
  http.open_timeout = TIMEOUT
  http.read_timeout = TIMEOUT

  request = Net::HTTP::Get.new(uri)
  request["Accept"] = "application/json"
  request["Authorization"] = "Bearer #{api_key}"
  http.request(request)
end

# Errors come back as {"error": {"code", "message"}}: 401 for a bad key,
# 402 when the account is out of credit, 429 when rate limited.
def error_message(response)
  JSON.parse(response.body).dig("error", "message") || response.body
rescue StandardError
  response.body
end

# Results sit under data.sources, not at the top level.
def parse_results(payload)
  data = payload.is_a?(Hash) ? payload["data"] : nil
  sources = data.is_a?(Hash) ? data["sources"] : nil

  Array(sources).filter_map do |item|
    next unless item.is_a?(Hash)

    url = item["url"].to_s
    next if url.empty?

    snippet = item["snippet"].to_s
    snippet = Array(item["highlights"]).join(" ") if snippet.strip.empty?
    snippet = snippet.gsub(/\s+/, " ").strip
    { "title" => item["title"].to_s, "url" => url, "snippet" => snippet[0, 400] }
  end
end

def main(argv)
  query = argv[0].to_s.strip
  max_results = (argv[1] || 10).to_i
  max_results = 10 if max_results <= 0

  fail_with("Usage: specstream.rb \"<query>\" [max_results]") if query.empty?

  api_key = ENV["CLACKY_SEARCH_KEY"].to_s.strip
  fail_with("SpecStream API key is not configured") if api_key.empty?

  begin
    response = fetch(search_uri(query, max_results), api_key)
  rescue StandardError => e
    fail_with("SpecStream request failed: #{e.message}")
  end

  unless response.is_a?(Net::HTTPSuccess)
    fail_with("SpecStream returned #{response.code}: #{error_message(response).to_s[0, 200]}")
  end

  begin
    payload = JSON.parse(response.body)
  rescue JSON::ParserError => e
    fail_with("SpecStream returned malformed JSON: #{e.message}")
  end

  puts JSON.generate(parse_results(payload))
end

main(ARGV) if __FILE__ == $PROGRAM_NAME
