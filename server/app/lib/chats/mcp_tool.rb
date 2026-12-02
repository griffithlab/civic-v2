require "json_schemer"

module Chats
  class McpTool < RubyLLM::Tool
    def initialize(client, tool)
      @client = client
      @tool = tool
    end

    def name = @tool.name
    def description = @tool.description
    def parameters_schema = @tool.input_schema

    def execute(**arguments)
      return { error: "Invalid arguments for #{name}" } unless JSONSchemer.schema(parameters_schema).valid?(arguments.deep_stringify_keys)

      # Preserve MCP content, structuredContent and isError together. The SDK
      # owns protocol/session handling; RubyLLM persists this ordinary JSON
      # tool result and sends it back to Bedrock. No provider-hosted MCP.
      @client.call_tool(name: name, arguments: arguments).fetch("result")
    end
  end
end
