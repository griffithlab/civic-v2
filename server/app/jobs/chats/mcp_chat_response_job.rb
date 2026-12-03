module Chats
  class McpChatResponseJob < ChatJob
    def answer(chat)
      settings = Rails.application.config_for(:mcps).fetch(:mcp_servers).fetch(:civic)
      mcp = RubyLLM.mcp(url: settings.fetch(:url), timeout: 30, input_requests: false)
      begin
        raise Stopped, "The CIViC search service is temporarily unavailable." if mcp.tools.empty?
        chat.with_mcp(mcp)
          .with_instructions(Constants::MCP_INSTRUCTIONS)
          .complete { |_chunk| }
      ensure
        begin
          mcp.close
        rescue StandardError => error
          # Cleanup must not hide an already persisted response or job failure.
          Rails.logger.warn("MCP session cleanup failed: #{error.class.name}")
        end
      end
    end
  end
end
