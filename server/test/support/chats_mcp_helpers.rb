module ChatsMcpHelpers
  def stub_civic_mcp(stubs, empty: false, discovery_error: false, close_error: false, &call)
    state = { methods: [], closes: 0 }
    url = Rails.application.config_for(:mcps).fetch(:mcp_servers).fetch(:civic).fetch(:url)
    stubs.post(url) do |env|
      request = JSON.parse(env.body)
      method = request.fetch("method")
      state[:methods] << method
      case method
      when "server/discover"
        mcp_reply(env, request, error: { code: -32601, message: "Method not found" })
      when "initialize"
        assert_equal 30, env.request.timeout
        mcp_reply(env, request, result: { protocolVersion: "2025-03-26", capabilities: { tools: {} },
          serverInfo: { name: "CIViC fixture", version: "1" }, instructions: "Server-provided hint" }, session: true)
      when "notifications/initialized"
        assert_equal "fixture-session", env.request_headers["Mcp-Session-Id"]
        [ 202, {}, "" ]
      when "tools/list"
        raise Faraday::TimeoutError, "fixture discovery timeout" if discovery_error
        assert_equal "fixture-session", env.request_headers["Mcp-Session-Id"]
        result = if empty || request.dig("params", "cursor")
          { tools: [] }
        else
          { tools: [ { name: "search_civic", description: "Search CIViC", annotations: { readOnlyHint: true },
            inputSchema: { type: "object", properties: { query: { type: "string" } }, required: [ "query" ], additionalProperties: false } } ], nextCursor: "page2" }
        end
        mcp_reply(env, request, result: result)
      when "tools/call"
        assert_equal "fixture-session", env.request_headers["Mcp-Session-Id"]
        assert_equal "search_civic", request.dig("params", "name")
        result = call ? call.call(request.dig("params", "arguments")) : { content: [ { type: "text", text: "CIViC result" } ] }
        mcp_reply(env, request, result: result)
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

  def mcp_reply(env, request, result: nil, error: nil, session: false)
    headers = Faraday::Utils::Headers.new("content-type" => "text/event-stream")
    headers["mcp-session-id"] = "fixture-session" if session
    env.response_headers = headers
    payload = { jsonrpc: "2.0", id: request.fetch("id") }
    payload[error ? :error : :result] = error || result
    chunk = "event: message\ndata: #{payload.to_json}\n\n"
    # Match Faraday 2's real streaming adapter: headers arrive with the chunk,
    # before the native MCP client stops reading a completed SSE response.
    env.request.on_data.call(chunk, chunk.bytesize, env)
    [ 200, headers, "" ]
  end
end
