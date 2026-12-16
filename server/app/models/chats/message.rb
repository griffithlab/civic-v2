module Chats
  class Message < ApplicationRecord
    self.table_name = "chats_messages"

    acts_as_message chat_class: "Chats::Chat", chat_foreign_key: :chat_id
    has_many_attached :attachments

    after_create_commit :broadcast_message_append
    after_update_commit :broadcast_message_update

    def visible_in_chat?
      role == "user" || role == "tool" || (role == "assistant" && (content.present? || tool_call?))
    end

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
      return unless visible_in_chat?
      return if Chats::Chat.where(id: chat_id, deleted: true).exists?

      broadcast_append_to chat.user, chat,
        target: "messages",
        partial: "chats/messages/message",
        locals: { message: self }
    end

    def broadcast_message_update
      # RubyLLM first saves an empty assistant row, often before the browser
      # subscribes. Turbo append inserts the completed row and deduplicates by id.
      if role_before_last_save == "assistant" && content_before_last_save.blank? && finish_reason_before_last_save.nil?
        return broadcast_message_append
      end

      return unless visible_in_chat?
      return if Chats::Chat.where(id: chat_id, deleted: true).exists?

      broadcast_replace_to chat.user, chat,
        target: "message_#{id}",
        partial: "chats/messages/message",
        locals: { message: self }
    end
  end
end
