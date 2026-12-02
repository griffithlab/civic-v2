require "test_helper"
require "faraday/adapter/test"

class Chats::McpClientTest < ActiveSupport::TestCase
  test "official SDK discovers paginated tools invokes them in parallel and closes its HTTP session" do
    methods = []
    barrier = Concurrent::CyclicBarrier.new(2)
    stubs = Faraday::Adapter::Test::Stubs.new
    6.times do
      stubs.post("/mcp") do |env|
        request = JSON.parse(env.body)
        methods << request.fetch("method")
        result = case request.fetch("method")
        when "initialize"
          { protocolVersion: "2025-03-26", capabilities: { tools: {} }, serverInfo: { name: "fixture", version: "1" } }
        when "notifications/initialized"
          next [ 202, {}, "" ]
        when "tools/list"
          if request.dig("params", "cursor")
            { tools: [] }
          else
            { tools: [ { name: "search_civic", description: "Search CIViC", inputSchema: { type: "object", properties: { query: { type: "string" } }, required: [ "query" ] } } ], nextCursor: "page2" }
          end
        when "tools/call"
          assert_equal "search_civic", request.dig("params", "name")
          assert barrier.wait(5), "Both MCP calls should start before either finishes"
          query = request.dig("params", "arguments", "query")
          { content: [ { type: "text", text: "#{query} result" } ], structuredContent: { gene: query }, isError: false }
        else
          flunk "Unexpected MCP method"
        end
        envelope = { jsonrpc: "2.0", id: request["id"], result: result }.to_json
        if request["method"] == "tools/call"
          [ 200, { "Content-Type" => "text/event-stream" }, "event: message\ndata: #{envelope}\n\n" ]
        else
          [ 200, { "Content-Type" => "application/json", "Mcp-Session-Id" => "fixture-session" }, envelope ]
        end
      end
    end
    stubs.delete("/mcp") { [ 200, {}, "" ] }
    transport = MCP::Client::HTTP.new(url: "https://fixture.example/mcp") { |connection| connection.adapter :test, stubs }
    Chats::McpClient.open(transport: transport) do |tools|
      assert_equal [ "search_civic" ], tools.map(&:name)
      assert_equal [ "query" ], tools.first.parameters_schema.fetch("required")
      results = %w[BRAF KRAS].map { |query| Thread.new { tools.first.call(query: query) } }.map(&:value)
      assert_equal %w[BRAF KRAS], results.map { |result| result.dig("structuredContent", "gene") }
      assert tools.first.call(query: 2).key?(:error)
    end
    assert_equal [ "initialize", "notifications/initialized", "tools/list", "tools/list", "tools/call", "tools/call" ], methods
    assert_nil transport.session_id
    stubs.verify_stubbed_calls
  end

  test "session is closed when tool discovery fails" do
    transport = Object.new
    def transport.connect(**) = { "protocolVersion" => "2025-03-26", "capabilities" => {} }
    def transport.send_request(**) = raise(Faraday::TimeoutError, "fixture timeout")
    def transport.close = @closed = true
    def transport.closed? = @closed
    assert_raises(Faraday::TimeoutError) { Chats::McpClient.open(transport: transport) { flunk } }
    assert transport.closed?
  end
end
