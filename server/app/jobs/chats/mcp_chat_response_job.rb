module Chats
  class McpChatResponseJob < ChatJob
    def answer(chat)
      McpClient.open do |tools|
        raise Stopped, "The CIViC search service is temporarily unavailable." if tools.empty?
        chat.with_instructions(Constants::MCP_INSTRUCTIONS)
          .with_tools(*tools)
          .complete { |_chunk| }
      end
    end
  end
end
