module Chats
  class Message < ApplicationRecord
    self.table_name = "chats_messages"

    acts_as_message chat_class: "Chats::Chat", chat_foreign_key: :chat_id
    has_many_attached :attachments

    after_create_commit :broadcast_message_append
    after_update_commit :broadcast_message_replace

    def to_partial_path
      "chats/messages/message"
    end

    def broadcast_append_chunk(content)
      broadcast_append_to chat.user, chat,
        target: "message_#{id}_content",
        partial: "chats/messages/content",
        locals: { content: content }
    end

    def broadcast_message_append
      if role == "assistant"
        broadcast_remove_to chat.user, chat, target: "typing_placeholder"
      end

      broadcast_append_to chat.user, chat,
        target: "messages",
        partial: "chats/messages/message",
        locals: { message: self }
    end

    def broadcast_message_replace
      broadcast_replace_to chat.user, chat,
        target: "message_#{id}",
        partial: "chats/messages/message",
        locals: { message: self }
    end
  end
end
