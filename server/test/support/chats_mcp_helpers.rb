require "mcp/client"

module ChatsMcpHelpers
  def with_civic_mcp_stubs(stubs)
    transport_class = Class.new(MCP::Client::HTTP)
    transport_class.define_method(:initialize) do |**options, &configure|
      super(**options) do |connection|
        configure&.call(connection)
        connection.adapter :test, stubs
      end
    end
    stub_const(MCP::Client, :HTTP, transport_class) { yield }
  end

  def stub_civic_mcp(stubs, empty: false, discovery_error: false, close_error: false, &call)
    state = { methods: [], closes: 0 }
    url = Rails.application.config_for(:mcps).fetch(:mcp_servers).fetch(:civic).fetch(:url)
    stubs.post(url) do |env|
      request = JSON.parse(env.body)
      method = request.fetch("method")
      state[:methods] << method
      case method
      when "initialize"
        assert_equal 30, env.request.timeout
        mcp_reply(request, result: { protocolVersion: "2025-03-26", capabilities: { tools: {} },
          serverInfo: { name: "CIViC fixture", version: "1" } }, session: true)
      when "notifications/initialized"
        assert_equal "fixture-session", env.request_headers["Mcp-Session-Id"]
        [ 202, {}, "" ]
      when "tools/list"
        raise Faraday::TimeoutError, "fixture discovery timeout" if discovery_error
        assert_equal "fixture-session", env.request_headers["Mcp-Session-Id"]
        result = if empty || request.dig("params", "cursor")
          { tools: [] }
        else
          { tools: [ { name: "search_civic", description: "Search CIViC",
            inputSchema: { type: "object", properties: { query: { type: "string" } }, required: [ "query" ], additionalProperties: false } } ], nextCursor: "page2" }
        end
        mcp_reply(request, result: result)
      when "tools/call"
        assert_equal "fixture-session", env.request_headers["Mcp-Session-Id"]
        assert_equal "search_civic", request.dig("params", "name")
        result = call ? call.call(request.dig("params", "arguments")) : { content: [ { type: "text", text: "CIViC result" } ] }
        mcp_reply(request, result: result)
      else
        flunk "Unexpected MCP method #{method}"
      end
    end
    stubs.delete(url) do |env|
      assert_equal "fixture-session", env.request_headers["Mcp-Session-Id"]
      state[:closes] += 1
      raise Faraday::TimeoutError, "fixture cleanup timeout" if close_error
      [ 200, {}, "" ]
    end
    state
  end

  def mcp_reply(request, result:, session: false)
    headers = Faraday::Utils::Headers.new("content-type" => "application/json")
    headers["mcp-session-id"] = "fixture-session" if session
    [ 200, headers, { jsonrpc: "2.0", id: request.fetch("id"), result: result }.to_json ]
  end
end
