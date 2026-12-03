require "test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::RequiredToolTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  class DocumentationTool < RubyLLM::Tool
    description "Fetch a local documentation fixture"
    parameter :query, type: :string
    def execute(query:)
      { title: "CIViC", contents: "Documentation for #{query}" }.to_json
    end
  end

  %w[development production].each do |environment|
  test "#{environment} routes structured tool requests and replays persisted results after reload" do
    requests = []
    stubs = Faraday::Adapter::Test::Stubs.new
    3.times do |index|
      stubs.post(environment == "production" ? "/openai/v1/responses" : "/v1/responses") do |env|
        if environment == "production"
          assert_equal "bedrock-mantle.us-west-2.api.aws", env.url.host
          assert_match %r{/us-west-2/bedrock-mantle/aws4_request}, env.request_headers.fetch("Authorization")
        else
          assert_equal "api.openai.com", env.url.host
          assert_equal "Bearer fixture-openai-key", env.request_headers.fetch("Authorization")
        end
        request = JSON.parse(env.body)
        requests << request
        assert_equal Chats::Models::ANSWER, request.fetch("model")
        assert_equal "json_schema", request.dig("text", "format", "type")
        assert_equal true, request.dig("text", "format", "strict")
        assert_equal true, request.fetch("stream")
        output = if index.zero?
          [ { type: "function_call", call_id: "fixture-lookup", name: DocumentationTool.new.name, arguments: { query: "curation" }.to_json } ]
        else
          answer_output({ answer_text: "The curation answer [1](https://docs.civicdb.org/)", sources_cited: [ { title: "CIViC", link: "https://docs.civicdb.org/" } ] }.to_json)
        end
        responses_stream_response(env, output: output)
      end
    end

    with_llm_stubs(stubs, environment: environment) do
      chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
      configure_chat(chat)
      response = chat.ask("How do I curate?") { |_chunk| }
      assert_equal "The curation answer [1](https://docs.civicdb.org/)", response.parsed.fetch("answer_text")
      assert_equal "required", requests.first["tool_choice"]
      assert_nil requests.second["tool_choice"]
      assert requests.second.fetch("input").any? { |item| item["type"] == "function_call_output" }
      assert_equal 2, chat.ruby_llm_usages.count
      assert chat.cost.total.positive?
      assert_equal 10, chat.messages.where(role: "assistant").last.tokens.thinking
      assert chat.messages.where(role: "assistant").last.content.is_a?(String)
      assert_equal 1, RubyLLM::ActiveRecord::ToolCall.count

      tool_message = chat.messages.joins(:ruby_llm_tool_calls).first
      html = ApplicationController.render(partial: "chats/messages/tool_calls", locals: { message: tool_message.reload })
      assert_includes html, DocumentationTool.new.name
      assert_includes html, "curation"
      configure_chat(chat.reload)
      chat.ask("And next?") { |_chunk| }
      assert requests.last.fetch("input").any? { |item| item["type"] == "function_call_output" }
      assert_equal 3, chat.ruby_llm_usages.count
      assert_equal 3, requests.size
    end
  end
  end

  test "Titan query embeddings use Bedrock InvokeModel and the fixed normalized contract" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do |env|
      assert_equal "bedrock-runtime.us-west-2.amazonaws.com", env.url.host
      assert_match %r{/us-west-2/bedrock/aws4_request}, env.request_headers.fetch("Authorization")
      assert_equal({ "inputText" => "query", "dimensions" => 1024, "normalize" => true }, JSON.parse(env.body))
      [ 200, { "Content-Type" => "application/json" }, { embedding: [ 1.0 ] + Array.new(1023, 0.0), inputTextTokenCount: 2 }.to_json ]
    end
    with_bedrock_stubs(stubs) { assert_equal 1024, Chats::Embeddings.embed("query").size }
  end

  private

  def configure_chat(chat)
    chat.with_model(Chats::Models::ANSWER, provider: Chats::Models::PROVIDER, protocol: Chats::Models::PROTOCOL)
      .with_tools(DocumentationTool)
      .with_tool_options(choice: :required, concurrency: true)
      .with_schema(Chats::ChatResponseSchema)
  end
end
