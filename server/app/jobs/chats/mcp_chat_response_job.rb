module Chats
  class McpChatResponseJob < ChatJob
    MAX_TOOL_ROUNDS = 8

    def answer(chat)
      settings = Rails.application.config_for(:mcps).fetch(:mcp_servers).fetch(:civic)
      mcp = RubyLLM.mcp(url: settings.fetch(:url), timeout: 30, input_requests: false)
      begin
        chat.with_mcp(mcp)
        require_search_tools!(chat)
        chat.with_instructions(Constants::MCP_INSTRUCTIONS)
          .with_tool_options(rounds: MAX_TOOL_ROUNDS)
          .before_request { require_search_tools!(chat) }
          .complete { |_chunk| }
      rescue RubyLLM::ToolRoundLimitError
        raise Stopped, "The search reached its limit. Please try a narrower question."
      ensure
        begin
          mcp.close
        rescue StandardError => error
          # Cleanup must not hide an already persisted response or job failure.
          Rails.logger.warn("MCP session cleanup failed: #{error.class.name}")
        end
      end
    end

    private

    # RubyLLM removes an unreachable server's tools between rounds. Stop before
    # another model request, but allow the model to correct invalid arguments.
    def require_search_tools!(chat)
      raise Stopped, "The CIViC search service is temporarily unavailable." if chat.tools.empty?
    end
  end
end
