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

  test "structured tool requests persist results and replay them after reload" do
    requests = []
    stubs = Faraday::Adapter::Test::Stubs.new
    3.times do |index|
      stubs.post("/v1/responses") do |env|
        assert_equal "api.openai.com", env.url.host
        assert_equal "Bearer fixture-openai-key", env.request_headers.fetch("Authorization")
        request = JSON.parse(env.body)
        requests << request
        assert_equal RubyLLM.config.default_model, request.fetch("model")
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

    with_openai_stubs(stubs) do
      chat = users(:curator).chats.create!(model: RubyLLM.config.default_model)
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

  private

  def configure_chat(chat)
    chat.with_model(RubyLLM.config.default_model)
      .with_tools(DocumentationTool)
      .with_tool_options(choice: :required, concurrency: true)
      .with_schema(Chats::ChatResponseSchema)
  end
end
