# frozen_string_literal: true

require "spec_helper"
require "zlib"
require "clacky/server/http_server"

RSpec.describe "HttpServer static response compression" do
  # WEBrick's own HTTPResponse stores headers in a Hash and treats a nil value
  # as "delete", which is exactly what the code under test relies on.
  class CompressionResponse
    attr_accessor :status, :body
    attr_reader :headers

    def initialize(status: 200, body: "", content_type: nil)
      @status  = status
      @body    = body
      @headers = {}
      @headers["Content-Type"] = content_type if content_type
    end

    def [](key)
      @headers[key]
    end

    def []=(key, value)
      value.nil? ? @headers.delete(key) : @headers[key] = value
    end
  end

  # Bypasses HttpServer#initialize: compression only needs the gzip cache
  # state, and building a real server per example opens sockets the suite
  # already leaks.
  let(:server) do
    instance = Clacky::Server::HttpServer.allocate
    instance.instance_variable_set(:@compressed_bodies, {})
    instance.instance_variable_set(:@compressed_bodies_mutex, Mutex.new)
    instance.instance_variable_set(:@compressed_bodies_bytes, 0)
    instance
  end

  def build_req(accept: "gzip, deflate", method: "GET", path: "/app.css")
    double("req", request_method: method, path: path, "[]": accept)
  end

  let(:payload) { "body{color:#333}\n" * 500 }

  it "gzips a large stylesheet and keeps the length honest" do
    res = CompressionResponse.new(body: payload.dup, content_type: "text/css")
    server.send(:compress_response, build_req, res)

    expect(res["Content-Encoding"]).to eq("gzip")
    expect(res["Vary"]).to eq("Accept-Encoding")
    expect(res.body.bytesize).to eq(res["Content-Length"].to_i)
    expect(res.body.bytesize).to be < payload.bytesize
    expect(Zlib.gunzip(res.body)).to eq(payload)
  end

  it "leaves responses alone when the client does not accept gzip" do
    res = CompressionResponse.new(body: payload.dup, content_type: "text/css")
    server.send(:compress_response, build_req(accept: "br"), res)

    expect(res["Content-Encoding"]).to be_nil
    expect(res.body).to eq(payload)
  end

  it "skips bodies below the threshold and non-text types" do
    small = CompressionResponse.new(body: "a{}", content_type: "text/css")
    server.send(:compress_response, build_req, small)
    expect(small["Content-Encoding"]).to be_nil

    image = CompressionResponse.new(body: payload.dup, content_type: "image/png")
    server.send(:compress_response, build_req, image)
    expect(image["Content-Encoding"]).to be_nil
  end

  it "skips HEAD requests and non-200 responses" do
    head = CompressionResponse.new(body: payload.dup, content_type: "text/css")
    server.send(:compress_response, build_req(method: "HEAD"), head)
    expect(head["Content-Encoding"]).to be_nil

    not_found = CompressionResponse.new(status: 404, body: payload.dup, content_type: "text/css")
    server.send(:compress_response, build_req, not_found)
    expect(not_found["Content-Encoding"]).to be_nil
  end

  it "compresses each path only once" do
    first  = CompressionResponse.new(body: payload.dup, content_type: "text/css")
    second = CompressionResponse.new(body: payload.dup, content_type: "text/css")
    server.send(:compress_response, build_req, first)
    server.send(:compress_response, build_req, second)

    expect(second.body).to equal(first.body)
  end

  describe "#accepts_gzip?" do
    {
      "gzip"          => true,
      "deflate, gzip" => true,
      "gzip;q=0.8"    => true,
      "gzip;q=0"      => false,
      "br"            => false,
      "*"             => false,
      ""              => false
    }.each do |header, expected|
      it "returns #{expected} for #{header.inspect}" do
        expect(server.send(:accepts_gzip?, header)).to be(expected)
      end
    end
  end
end
