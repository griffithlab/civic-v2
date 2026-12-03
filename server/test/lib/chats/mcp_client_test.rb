require "test_helper"
require_relative "../../support/chats_llm_helpers"
require_relative "../../support/chats_mcp_helpers"

class Chats::McpClientTest < ActiveSupport::TestCase
  include ChatsLlmHelpers
  include ChatsMcpHelpers

  test "native MCP negotiates legacy SSE sessions paginates and executes tools concurrently" do
    barrier = Concurrent::CyclicBarrier.new(2)
    stubs = Faraday::Adapter::Test::Stubs.new
    state = stub_civic_mcp(stubs) do |arguments|
      query = arguments.fetch("query")
      if query.is_a?(String)
        assert barrier.wait(5), "Both MCP calls should overlap"
        { content: [ { type: "text", text: "#{query} result" } ], isError: false }
      else
        { content: [ { type: "text", text: "Invalid arguments: expected string" } ], isError: true }
      end
    end
    with_openai_stubs(stubs) do
      mcp = client
      begin
        assert_equal [ "search_civic" ], mcp.tools.map(&:name)
        tool = mcp.tools.first
        assert_equal [ "query" ], tool.parameters_schema.fetch("required")
        results = %w[BRAF KRAS].map { |query| Thread.new { tool.call(query: query) } }.map(&:value)
        assert_equal [ "BRAF result", "KRAS result" ], results.map(&:content)
        assert_match(/Invalid arguments/, tool.call(query: 123).fetch(:error))
      ensure
        mcp.close
      end
    end
    assert_equal 2, state[:methods].count("tools/list")
    assert_equal 3, state[:methods].count("tools/call")
    assert_equal 1, state[:closes]
  end

  test "native result selection preserves text and structured-only content" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stub_civic_mcp(stubs) do |arguments|
      case arguments.fetch("query")
      when "structured"
        { content: [], structuredContent: { id: 42 } }
      when "mixed"
        { content: [ { type: "text", text: "CIViC result 42" } ], structuredContent: { id: 42 } }
      when "error"
        { content: [ { type: "text", text: "Search unavailable" } ], isError: true }
      end
    end
    with_openai_stubs(stubs) do
      mcp = client
      begin
        tool = mcp.tools.first
        assert_equal({ "id" => 42 }, JSON.parse(tool.call(query: "structured").content))
        mixed = tool.call(query: "mixed")
        assert_equal "CIViC result 42", mixed.content
        assert_equal({ "id" => 42 }, mixed.to_h.fetch("structuredContent"))
        assert_equal({ error: "Search unavailable" }, tool.call(query: "error"))
      ensure
        mcp.close
      end
    end
  end

  private

  def client
    url = Rails.application.config_for(:mcps).fetch(:mcp_servers).fetch(:civic).fetch(:url)
    RubyLLM.mcp(url: url, timeout: 30, input_requests: false)
  end
end
