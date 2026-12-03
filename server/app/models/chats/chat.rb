module Chats
  class Chat < ApplicationRecord
    self.table_name = "chats_chats"

    CHAT_TYPES = %w[curation mcp].freeze

    acts_as_chat messages_foreign_key: :chat_id,
                 message_class: "Chats::Message"

    belongs_to :user, class_name: "::User"

    validates :chat_type, inclusion: { in: CHAT_TYPES }
    validates :public_id, uniqueness: true, allow_nil: true

    scope :active, -> { where(deleted: false) }
    scope :deleted, -> { where(deleted: true) }
    scope :publicly_shared, -> { active.where(is_public: true).where.not(public_id: nil) }

    def soft_delete!
      update!(deleted: true, is_public: false, public_id: nil, cancelled: true)
    end

    def make_public!
      update!(is_public: true, public_id: public_id || SecureRandom.uuid)
    end

    def make_private!
      update!(is_public: false, public_id: nil)
    end

    def shared?
      is_public? && public_id.present?
    end

    def curation?
      chat_type == "curation"
    end

    def mcp?
      chat_type == "mcp"
    end

    def display_name
      name.presence || model&.name || "Chat"
    end

    def pending_response_message
      return if deleted? || response_error.present?

      question = messages.where(role: :user).order(:id).last
      return unless question

      # System instructions, tool calls and unfinished assistant placeholders
      # can follow the question without answering it.
      finished = messages.where(role: :assistant).where("chats_messages.id > ?", question.id)
        .where.not(finish_reason: nil).where.missing(:ruby_llm_tool_calls).exists?
      question unless finished
    end

    def response_pending?
      pending_response_message.present?
    end

    def enqueue_response(message)
      job = mcp? ? McpChatResponseJob : ChatResponseJob
      raise ActiveJob::EnqueueError, "Response job was not enqueued" unless job.perform_later(id, message.id)
      true
    rescue StandardError => error
      Rails.logger.error("Could not queue chat #{id}: #{error.class.name}")
      update!(response_error: "Your question could not be queued. Please try again.")
      false
    ensure
      broadcast_response_update
    end

    def broadcast_response_update
      return if reload.deleted?

      Turbo::StreamsChannel.broadcast_replace_to user, self,
        target: "response_status", partial: "chats/chats/response_status", locals: { chat: self }
      Turbo::StreamsChannel.broadcast_replace_to user, self,
        target: "chat_usage", partial: "chats/chats/usage", locals: { chat: self }
      # Updating only Send preserves any follow-up being drafted in the input.
      Turbo::StreamsChannel.broadcast_replace_to user, self,
        target: "chat_send", partial: "chats/messages/submit", locals: { chat: self }
    end

    def broadcast_renamed
      Turbo::StreamsChannel.broadcast_render_to(
        user,
        self,
        template: "chats/chats/name_updated_chat_stream",
        locals: { chat: self },
      )

      Turbo::StreamsChannel.broadcast_render_to(
        user,
        "chats",
        template: "chats/chats/name_updated_global_stream",
        locals: { chat: self },
      )
    end
  end
end
