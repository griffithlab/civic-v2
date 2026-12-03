module Chats
  class McpChatResponseJob < ChatJob
    def perform(chat_id)
      chat = Chats::Chat.find(chat_id)
      McpClient.open do |tools|
        configure_chat(chat).with_instructions(Constants::MCP_INSTRUCTIONS)
          .with_tools(*tools)
          .complete { |_chunk| }
      end
    end
  end
end
