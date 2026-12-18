# frozen_string_literal: true

require "spec_helper"
require "clacky/media/openai_responses_video"

FakeResponsesHTTPResponse = Struct.new(:status, :body) do
  def success?
    status < 400
  end
end

FakeResponsesConnection = Struct.new(:requests, :queue) do
  def post(path)
    request = Struct.new(:headers, :body).new({}, nil)
    yield request
    requests << { "path" => path, "headers" => request.headers, "body" => JSON.parse(request.body) }
    entry = queue.shift
    if entry.is_a?(Hash) && entry.key?(:__status)
      FakeResponsesHTTPResponse.new(entry[:__status], JSON.generate(entry[:__body]))
    elsif entry.is_a?(Array)
      FakeResponsesHTTPResponse.new(200, JSON.generate("output" => entry))
    else
      FakeResponsesHTTPResponse.new(200, JSON.generate(entry))
    end
  end
end

RSpec.describe Clacky::Media::OpenAIResponsesVideo do
  let(:entry) do
    {
      "model"    => "oc-gpt-6.3-astra",
      "base_url" => "https://api.openclacky.com/v1",
      "api_key"  => "clacky-test"
    }
  end

  let(:requests) { [] }
  let(:ffmpeg_cmds) { [] }

  def stub_upstream(requests, bodies)
    allow(Faraday).to receive(:new).and_return(FakeResponsesConnection.new(requests, bodies.dup))
  end

  def stub_video_tools(ffmpeg_cmds, duration: 4.0, frame_count: 2, has_audio: true, frame_bytes: "JPEGDATA")
    streams = [{ "codec_type" => "video", "width" => 1280, "height" => 720, "r_frame_rate" => "30/1" }]
    streams << { "codec_type" => "audio" } if has_audio
    probe_json = JSON.generate(
      "streams" => streams,
      "format" => { "duration" => duration.to_s }
    )

    allow(Clacky::Utils::VideoCompressor).to receive(:ffmpeg_path).and_return("/usr/bin/ffmpeg")
    allow(Clacky::Utils::VideoCompressor).to receive(:ffprobe_path).and_return("/usr/bin/ffprobe")

    allow(Open3).to receive(:capture3) do |*cmd|
      ffmpeg_cmds << cmd
      if cmd.first.include?("ffprobe")
        next [probe_json, "", double("status", success?: true)]
      end

      output = cmd.last
      if output.to_s.end_with?("%05d.jpg")
        dir = File.dirname(output)
        (1..frame_count).each do |i|
          File.binwrite(File.join(dir, format("frame-%05d.jpg", i)), frame_bytes)
        end
      elsif output.to_s.end_with?(".wav")
        File.binwrite(output, "RIFF" + ("\x00" * 64))
      end
      ["", "", double("status", success?: true)]
    end
  end

  def metadata_call(call_id = "call_meta")
    { "type" => "video_metadata_call", "call_id" => call_id }
  end

  def read_call(call_id: "call_read", start_seconds: 0, end_seconds: 2,
                modalities: %w[frames audio], frames: { "fps" => 2 })
    {
      "type" => "video_read_call",
      "call_id" => call_id,
      "start_seconds" => start_seconds,
      "end_seconds" => end_seconds,
      "modalities" => modalities,
      "frames" => frames
    }
  end

  def message_output(text)
    [
      {
        "type" => "message",
        "role" => "assistant",
        "content" => [{ "type" => "output_text", "text" => text }]
      }
    ]
  end

  describe "#understand_video" do
    it "runs the client-side metadata + read loop and returns the final analysis" do
      stub_video_tools(ffmpeg_cmds)
      stub_upstream(requests, [
        [metadata_call, read_call],
        message_output("A red square moves on a blue background.")
      ])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"),
        mime_type: "video/mp4",
        prompt: "What happens in this clip?"
      )

      expect(result["success"]).to be true
      expect(result["analysis"]).to eq("A red square moves on a blue background.")
      expect(result["provider"]).to eq("openclacky")

      expect(requests.length).to eq(2)
      expect(requests[0]["path"]).to eq("responses")
      expect(requests[0]["headers"]["Authorization"]).to eq("Bearer clacky-test")
      expect(requests[0]["body"]["model"]).to eq("oc-gpt-6.3-astra")
      expect(requests[0]["body"]["tools"]).to eq([{ "type" => "video_read", "execution" => "client" }])
      first_content = requests[0]["body"]["input"].first["content"]
      expect(first_content.first).to eq("type" => "input_text", "text" => "What happens in this clip?")
      expect(first_content.last).to eq(
        "type" => "input_video_reference", "execution" => "client", "video_id" => "video_1"
      )

      replay = requests[1]["body"]["input"]
      expect(replay.find { |i| i["type"] == "video_metadata_call" }["execution"]).to eq("client")
      expect(replay.find { |i| i["type"] == "video_read_call" }["execution"]).to eq("client")

      meta_out = replay.find { |i| i["type"] == "video_metadata_call_output" }
      expect(meta_out["call_id"]).to eq("call_meta")
      expect(meta_out["execution"]).to eq("client")
      expect(meta_out["output"]["source_fps"]).to eq(30.0)
      expect(meta_out["output"]["duration_seconds"]).to eq(4.0)
      expect(meta_out["output"]["width"]).to eq(1280)
      expect(meta_out["output"]["has_audio"]).to be true

      read_out = replay.find { |i| i["type"] == "video_read_call_output" }
      expect(read_out["call_id"]).to eq("call_read")
      expect(read_out["status"]).to eq("completed")
      frames = read_out["output"]["frames"]
      expect(frames.map { |f| f["timestamp_seconds"] }).to eq([0.0, 0.5])
      expect(frames.first["image_url"]).to start_with("data:image/jpeg;base64,")
      expect(Base64.decode64(frames.first["image_url"].split(",", 2).last)).to eq("JPEGDATA")
      expect(read_out["output"]["audio"]["audio_url"]).to start_with("data:audio/wav;base64,")
      expect(read_out["output"]["audio"]["start_seconds"]).to eq(0.0)
    end

    it "caps the extraction fps and applies crop and scale filters" do
      stub_video_tools(ffmpeg_cmds)
      frames = {
        "fps" => 1000,
        "size" => { "width" => 320, "height" => 180 },
        "crop" => { "width" => 640, "height" => 360, "x" => 10, "y" => 20 }
      }
      stub_upstream(requests, [
        [read_call(start_seconds: 0, end_seconds: 4, modalities: ["frames"], frames: frames)],
        message_output("done")
      ])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )
      expect(result["success"]).to be true

      frame_cmd = ffmpeg_cmds.find { |c| c.include?("-vf") }
      vf = frame_cmd[frame_cmd.index("-vf") + 1]
      expect(vf).to eq("fps=15.000,crop=640:360:10:20,scale=320:180")

      read_out = requests[1]["body"]["input"].find { |i| i["type"] == "video_read_call_output" }
      expect(read_out["output"]).not_to have_key("audio")
    end

    it "caps extracted frames per call" do
      stub_video_tools(ffmpeg_cmds, duration: 10.0, frame_count: 120)
      stub_upstream(requests, [
        [read_call(start_seconds: 0, end_seconds: 10, modalities: ["frames"], frames: { "fps" => 1000 })],
        message_output("done")
      ])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )
      expect(result["success"]).to be true

      read_out = requests[1]["body"]["input"].find { |i| i["type"] == "video_read_call_output" }
      expect(read_out["output"]["frames"].length).to eq(60)
    end

    it "shrinks frames evenly to fit the total media budget across rounds" do
      stub_const("Clacky::Media::OpenAIResponsesVideo::MAX_TOTAL_MEDIA_BYTES", 400)
      stub_video_tools(ffmpeg_cmds, frame_count: 10, frame_bytes: "x" * 200, has_audio: false)
      stub_upstream(requests, [
        [read_call(modalities: ["frames"], frames: { "fps" => 10 })],
        [read_call(call_id: "call_read_2", modalities: ["frames"], frames: { "fps" => 10 })],
        message_output("done")
      ])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )
      expect(result["success"]).to be true

      read_outs = requests[2]["body"]["input"].select { |i| i["type"] == "video_read_call_output" }
      expect(read_outs.first["output"]["frames"].length).to eq(1)
      expect(read_outs.last["output"]).to include("media budget exhausted")
    end

    it "skips the audio slice when the source has no audio stream" do
      stub_video_tools(ffmpeg_cmds, has_audio: false)
      stub_upstream(requests, [
        [metadata_call, read_call(modalities: %w[frames audio])],
        message_output("silent clip")
      ])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )
      expect(result["success"]).to be true

      meta_out = requests[1]["body"]["input"].find { |i| i["type"] == "video_metadata_call_output" }
      expect(meta_out["output"]["has_audio"]).to be false
      read_out = requests[1]["body"]["input"].find { |i| i["type"] == "video_read_call_output" }
      expect(read_out["output"]).not_to have_key("audio")
    end

    it "replies with a diagnostic string when a read returns nothing" do
      stub_video_tools(ffmpeg_cmds, has_audio: false)
      stub_upstream(requests, [
        [read_call(modalities: ["audio"])],
        message_output("no audio to hear")
      ])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )
      expect(result["success"]).to be true

      read_out = requests[1]["body"]["input"].find { |i| i["type"] == "video_read_call_output" }
      expect(read_out["output"]).to include("No frames or audio")
    end

    it "removes the temporary video file after reading" do
      stub_video_tools(ffmpeg_cmds)
      stub_upstream(requests, [[metadata_call], message_output("ok")])

      described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )

      probe_cmd = ffmpeg_cmds.find { |c| c.first.include?("ffprobe") }
      expect(File.exist?(probe_cmd.last)).to be false
    end

    it "returns auth_required without calling upstream when the api key is missing" do
      expect(Faraday).not_to receive(:new)
      result = described_class.new(entry.merge("api_key" => "")).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("auth_required")
    end

    it "returns ffmpeg_missing when the local tools are unavailable" do
      allow(Clacky::Utils::VideoCompressor).to receive(:ffmpeg_path).and_return(nil)
      allow(Clacky::Utils::VideoCompressor).to receive(:ffprobe_path).and_return(nil)
      expect(Faraday).not_to receive(:new)

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("ffmpeg_missing")
    end

    it "surfaces an upstream error status" do
      stub_video_tools(ffmpeg_cmds)
      stub_upstream(requests, [{ __status: 400, __body: { "error" => { "message" => "bad request" } } }])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("api_error")
      expect(result["error"]).to include("Upstream 400")
      expect(result["error"]).to include("bad request")
    end

    it "maps transport failures to an api_error" do
      stub_video_tools(ffmpeg_cmds)
      connection = double("faraday connection")
      allow(connection).to receive(:post).and_raise(Faraday::ConnectionFailed.new("connection refused"))
      allow(Faraday).to receive(:new).and_return(connection)

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("api_error")
      expect(result["error"]).to include("connection refused")
    end

    it "returns empty_response when the model finishes without text" do
      stub_video_tools(ffmpeg_cmds)
      stub_upstream(requests, [
        [{ "type" => "message", "role" => "assistant", "content" => [] }]
      ])

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("empty_response")
    end

    it "gives up after MAX_ROUNDS of tool calls" do
      stub_video_tools(ffmpeg_cmds)
      stub_upstream(requests, Array.new(described_class::MAX_ROUNDS) { [metadata_call] })

      result = described_class.new(entry).understand_video(
        video_base64: Base64.strict_encode64("fake-video"), mime_type: "video/mp4"
      )

      expect(result["success"]).to be false
      expect(result["error_type"]).to eq("api_error")
      expect(result["error"]).to include("did not finish")
      expect(requests.length).to eq(described_class::MAX_ROUNDS)
    end
  end
end
