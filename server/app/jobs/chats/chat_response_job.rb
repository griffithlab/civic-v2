module Chats
  class ChatResponseJob < ChatJob
    def perform(chat_id)
      chat = Chats::Chat.find(chat_id)

      configure_chat(chat).with_instructions(Chats::Constants::CHAT_INSTRUCTIONS)
        .with_tools(Chats::SearchDocs)
        .with_schema(Chats::ChatResponseSchema)
        .complete { |_chunk| }
    end
  end
end
