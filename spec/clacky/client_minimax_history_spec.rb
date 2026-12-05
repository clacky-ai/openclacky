# frozen_string_literal: true

require "spec_helper"

RSpec.describe Clacky::Client, "MiniMax-M4 thinking on tool turns" do
  let(:model) { "MiniMax-M4" }
  let(:tool) { { type: "function", function: { name: "lookup", parameters: { type: "object" } } } }
  let(:messages) { [{ role: "user", content: "Look up the color" }] }
  let(:signature) { "synthetic-signature" }
  let(:reasoning) { "synthetic-reasoning" }
  let(:call) { { "id" => "call_1", "type" => "function", "function" => { "name" => "lookup", "arguments" => "{}" } } }

  def capture(client, data, messages, model_name = model)
    body = nil
    connection = instance_double(Faraday::Connection)
    allow(client).to receive(:openai_connection).and_return(connection)
    allow(client).to receive(:anthropic_connection).and_return(connection)
    allow(connection).to receive(:post) do |_path, &write|
      request = Struct.new(:body, :headers).new(nil, {})
      write.call(request)
      body = JSON.parse(request.body)
      instance_double(Faraday::Response, status: 200, headers: {}, body: data.to_json)
    end
    result = client.send_messages_with_tools(messages, model: model_name, tools: [tool], max_tokens: 4096)
    [result, body]
  end

  def store_tool_turn(client, result)
    history = Clacky::MessageHistory.new(messages)
    agent = Clacky::Agent.allocate
    agent.instance_variable_set(:@client, client)
    agent.instance_variable_set(:@history, history)
    allow(agent).to receive(:compress_messages_if_needed).and_return(nil)
    allow(agent).to receive(:call_llm).and_return(result)
    agent.send(:think)
    client.format_tool_results(result, [{ id: "call_1", content: "blue" }], model: model).each { |m| history.append(m) }
    history.to_api
  end

  {
    "anthropic-messages" => "https://api.minimax.io/anthropic",
    "openai-responses" => "https://api.minimax.io/v1",
    "openai-completions" => "https://api.minimax.io/v1"
  }.each do |format, base_url|
    context format do
      let(:client) { described_class.new("test-key", model: model, base_url: base_url, api_format: format) }
      let(:data) do
        case format
        when "anthropic-messages"
          { "content" => [
            { "type" => "thinking", "thinking" => reasoning, "signature" => signature },
            { "type" => "redacted_thinking", "data" => "opaque" },
            { "type" => "tool_use", "id" => "call_1", "name" => "lookup", "input" => {} }
          ], "stop_reason" => "tool_use" }
        when "openai-responses"
          { "output" => [
            { "id" => "rs_1", "type" => "reasoning", "summary" => [], "encrypted_content" => signature },
            { "id" => "fc_1", "type" => "function_call", "status" => "completed", "call_id" => "call_1", "name" => "lookup", "arguments" => "{}" }
          ], "status" => "completed" }
        else
          { "choices" => [{ "message" => { "role" => "assistant", "reasoning_content" => reasoning, "tool_calls" => [call] }, "finish_reason" => "tool_calls" }] }
        end
      end

      it "replays native reasoning with the matching tool call after a session round trip" do
        result, = capture(client, data, messages)
        persisted = Dir.mktmpdir do |dir|
          sessions = Clacky::SessionManager.new(sessions_dir: dir)
          id = Clacky::SessionManager.generate_id
          sessions.save(session_id: id, created_at: Time.now.iso8601, messages: store_tool_turn(client, result))
          Clacky::MessageHistory.new(sessions.load(id).fetch(:messages)).to_api
        end
        _, body = capture(client, data, persisted)
        case format
        when "anthropic-messages"
          expect(body["messages"][1]["content"]).to eq(data["content"])
          expect(body["messages"].last["content"].first["tool_use_id"]).to eq("call_1")
        when "openai-responses"
          expect(body["input"][1, 2]).to eq(data["output"])
          expect(body["input"].last["call_id"]).to eq("call_1")
        else
          expect(body["messages"][1]["reasoning_content"]).to eq(reasoning)
          expect(body["messages"][1]["tool_calls"]).to eq([call])
        end
      end

      unless format == "openai-completions"
        it "also binds an explicitly configured MiniMax gateway without saving its URL in history" do
          url = "https://gateway.example.test/tenant?profile=example"
          gateway = described_class.new("test-key", model: model, base_url: url, api_format: format, provider_id: "minimax")
          result, = capture(gateway, data, messages)
          history = store_tool_turn(gateway, result)
          expect(history.to_json).not_to include("gateway.example.test", "profile=example")
          expect(capture(gateway, data, history).last.to_json).to include(signature)
        end

        it "keeps native items out of edited histories and other models, endpoints and protocols" do
          result, = capture(client, data, messages)
          history = store_tool_turn(client, result)
          other = described_class.new("test-key", model: model, base_url: "https://example.org/v1", api_format: format)
          other_format = described_class.new("test-key", model: model, base_url: base_url, api_format: "openai-completions")
          different_provider = described_class.new("test-key", model: model, base_url: base_url, api_format: format, provider_id: "openai")
          responses = [
            capture(different_provider, data, history).last,
            capture(other, data, history).last,
            capture(client, data, history, "MiniMax-M3.1-Flash").last,
            capture(other_format, { "choices" => [{ "message" => { "content" => "ok" } }] }, history).last
          ]
          history[1][:tool_calls].first[:function][:arguments] = '{"edited":true}'
          responses << capture(client, data, history).last
          responses.each do |body|
            expect(body.to_json).not_to include(signature, "minimax_tool_turn")
          end
        end
      end
    end
  end

  it "assembles thinking and signature deltas separately from the streamed answer" do
    stream = Clacky::AnthropicStreamAggregator.new(preserve_thinking: true)
    stream.handle("content_block_start", { index: 0, content_block: { type: "thinking", thinking: "" } }.to_json)
    stream.handle("content_block_delta", { index: 0, delta: { type: "thinking_delta", thinking: reasoning } }.to_json)
    stream.handle("content_block_delta", { index: 0, delta: { type: "signature_delta", signature: signature } }.to_json)
    stream.handle("content_block_start", { index: 1, content_block: { type: "tool_use", id: "call_1", name: "lookup" } }.to_json)
    expect(stream.to_h["content"].first).to eq("type" => "thinking", "thinking" => reasoning, "signature" => signature)
    expect(stream.to_h["content"].last["type"]).to eq("tool_use")
  end

  it "retains opaque Responses items in their provider order on a streamed tool call" do
    stream = Clacky::OpenAIResponsesStreamAggregator.new(preserve_output: true)
    items = [
      { "id" => "rs_1", "type" => "reasoning", "encrypted_content" => signature },
      { "id" => "fc_1", "type" => "function_call", "name" => "lookup", "call_id" => "call_1", "arguments" => "{}" }
    ]
    [1, 0].each do |index|
      stream.handle({ type: "response.output_item.done", output_index: index, item: items[index] }.to_json)
    end
    expect(stream.to_h["output"]).to eq(items)
    stream.handle({ type: "response.completed", response: { output: items } }.to_json)
    expect(stream.to_h["output"]).to eq(items)
  end
end
