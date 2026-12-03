require "test_helper"
require_relative "../../support/chats_llm_helpers"
require_relative "../../support/chats_mcp_helpers"

class Chats::McpChatResponseJobTest < ActiveSupport::TestCase
  include ChatsLlmHelpers
  include ChatsMcpHelpers

  def with_llm_stubs(stubs, environment:)
    with_civic_mcp_stubs(stubs) { super { yield } }
  end

  %w[development production].each do |environment|
    test "#{environment} reattaches SDK MCP and replays old and new parallel tool results" do
      stubs = Faraday::Adapter::Test::Stubs.new
      barrier = Concurrent::CyclicBarrier.new(2)
      state = stub_civic_mcp(stubs) do |arguments|
        assert barrier.wait(5), "Both MCP tool calls should start before either finishes"
        { content: [ { type: "text", text: "CIViC #{arguments.fetch('query')}" } ] }
      end
      path = environment == "production" ? "/openai/v1/responses" : "/v1/responses"
      requests = []
      3.times do |index|
        stubs.post(path) do |env|
          request = JSON.parse(env.body)
          requests << request
          assert_equal Chats::Models::ANSWER, request.fetch("model")
          assert_includes request.to_json, "Anything else is out of scope"
          assert_includes request.to_json, "legacy content"
          output = if index.zero?
            assert_equal "required", request.fetch("tool_choice")
            %w[BRAF KRAS].map do |query|
              { type: "function_call", call_id: "lookup-#{query}", name: "search_civic", arguments: { query: query }.to_json }
            end
          else
            results = request.fetch("input").select { |item| item["type"] == "function_call_output" }
            assert_equal %w[legacy lookup-BRAF lookup-KRAS], results.map { |item| item.fetch("call_id") }.sort
            assert results.any? { |item| JSON.parse(item["output"]).dig("content", 0, "text") == "CIViC BRAF" }
            assert_nil request["tool_choice"] if index == 1
            answer_output("**CIViC** answer")
          end
          responses_stream_response(env, output: output)
        end
      end
      with_llm_stubs(stubs, environment: environment) do
        chat = users(:curator).chats.create!(chat_type: "mcp", model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
        assistant = chat.messages.create!(role: :assistant, finish_reason: "tool_calls")
        old_result = chat.messages.create!(role: :tool, content: { content: [ { type: "text", text: "legacy content" } ], isError: false }.to_json)
        RubyLLM::ActiveRecord::ToolCall.create!(message: assistant, result: old_result, tool_call_id: "legacy",
          name: "search_civic", arguments: { query: "legacy" })
        question = chat.messages.create!(role: :user, content: "Tell me about BRAF and KRAS")
        Chats::McpChatResponseJob.perform_now(chat.id, question.id)
        assert_nil chat.reload.response_error
        assert_equal 3, chat.messages.where(role: :tool).count
        assert_equal 2, chat.ruby_llm_usages.count
        question = chat.messages.create!(role: :user, content: "And next?")
        Chats::McpChatResponseJob.perform_now(chat.id, question.id)
        assert_nil chat.reload.response_error
        assert_equal 3, chat.ruby_llm_usages.count
        assert chat.cost.total.positive?
      end
      assert_equal 3, requests.size
      assert_equal 2, state[:methods].count("initialize")
      assert_equal 2, state[:closes]
    end
  end

  test "empty discovery timeout and tool timeout close the session and show an error" do
    %i[empty discovery_error tool_timeout].each do |failure|
      stubs = Faraday::Adapter::Test::Stubs.new
      options = failure == :tool_timeout ? {} : { failure => true }
      state = stub_civic_mcp(stubs, **options) { raise Faraday::TimeoutError, "tool timed out" }
      if failure == :tool_timeout
        stubs.post("/v1/responses") do |env|
          responses_stream_response(env, output: [ { type: "function_call", call_id: "timeout", name: "search_civic", arguments: { query: "BRAF" }.to_json } ])
        end
      end
      with_openai_stubs(stubs) do
        chat, question = new_question
        Chats::McpChatResponseJob.perform_now(chat.id, question.id)
        assert chat.reload.response_error.present?
        refute chat.response_pending?
        assert_equal(failure == :tool_timeout ? 1 : 0, chat.ruby_llm_usages.count)
      end
      assert_equal 1, state[:closes]
    end
  end

  test "blank answers fail and cleanup errors do not hide completed answers" do
    [ "", "**CIViC** answer" ].each do |content|
      stubs = Faraday::Adapter::Test::Stubs.new
      state = stub_civic_mcp(stubs, close_error: true)
      stubs.post("/v1/responses") { |env| responses_stream_response(env, output: answer_output(content)) }
      with_openai_stubs(stubs) do
        chat, question = new_question
        Chats::McpChatResponseJob.perform_now(chat.id, question.id)
        if content.empty?
          assert_match(/complete answer/, chat.reload.response_error)
        else
          assert_nil chat.reload.response_error
          assert_equal content, chat.messages.where(role: :assistant).last.content
        end
        assert_equal 1, chat.ruby_llm_usages.count
      end
      assert_equal 1, state[:closes]
    end
  end

  test "missing OpenAI credentials are diagnosed before MCP or inference requests" do
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output)
    Rails.logger.broadcast_to(logger)
    with_openai_stubs(Faraday::Adapter::Test::Stubs.new) do
      chat, question = new_question
      RubyLLM.config.openai_api_key = nil

      Chats::McpChatResponseJob.perform_now(chat.id, question.id)
      Chats::ChatNameJob.perform_now(chat.id, question.content)

      assert_equal "The answer could not be completed. Please try again later.", chat.reload.response_error
      assert_nil chat.name
      assert_empty chat.ruby_llm_usages
    end
    assert_equal 2, output.string.scan("OpenAI provider is not configured").size
    assert_includes output.string, "OPENAI_API_KEY"
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  private

  def new_question
    chat = users(:curator).chats.create!(chat_type: "mcp", model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    [ chat, chat.messages.create!(role: :user, content: "Tell me about BRAF") ]
  end
end
