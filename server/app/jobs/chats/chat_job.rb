module Chats
  class ChatJob < ::ApplicationJob
    class Stopped < RubyLLM::Error; end

    def perform(chat_id, message_id = nil)
      return unless message_id

      Chat.connection_pool.with_connection do |connection|
        # Reserve negative advisory-lock keys for chat responses. Keep the same
        # session through cleanup without holding a transaction across API calls.
        lock_id = -Integer(chat_id)
        connection.execute("SELECT pg_advisory_lock(#{lock_id})")
        begin
          perform_response(chat_id, message_id)
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{lock_id})")
        end
      end
    end

    def valid_answer?(response)
      response.content.is_a?(String) && response.content.present?
    end

    private

    def perform_response(chat_id, message_id)
      # A waiting delivery must read the state left by the previous job.
      chat = Chat.active.find_by(id: chat_id)
      # A system row or abandoned placeholder must not hide an unanswered question.
      return unless chat && chat.pending_response_message&.id == message_id

      begin
        # A crashed worker releases its advisory lock before its RubyLLM claim expires.
        return retry_job(wait: 1.minute) if chat.running?

        decision = RateLimit.check(chat.user)
        raise Stopped, decision.message if decision.exceeded?

        # A worker can stop between creating an empty placeholder and filling it.
        # Keep all messages with tools, attachments or recorded usage.
        chat.messages.where(role: :assistant, finish_reason: nil, content: [ nil, "" ])
          .where("chats_messages.id > ?", message_id)
          .where.missing(:ruby_llm_tool_calls, :ruby_llm_usages, :attachments_attachments).destroy_all

        chat.with_model(Models::ANSWER, provider: Models::PROVIDER, protocol: Models::PROTOCOL)
          .with_tool_options(choice: :required, concurrency: true)
          .before_request do
            raise RubyLLM::CancelledError, "Chat deleted" if Chat.where(id: chat.id, deleted: true).exists?
            decision = RateLimit.check(chat.user)
            raise Stopped, decision.message if decision.exceeded?
          end

        response = answer(chat)
        # If another process acquired the claim, complete returned the latest
        # message without answering. Leave that process's response status alone.
        return retry_job(wait: 1.minute) if chat.running?

        if response&.finish_reason.to_s == "max_tokens"
          raise Stopped, "The answer reached its length limit before completing. Please try a narrower question."
        end
        unless response&.finish_reason.to_s == "stop" && !response.tool_call? && valid_answer?(response)
          raise Stopped, "The model did not return a complete answer. Please try again."
        end
      rescue RubyLLM::CancelledError
        # RubyLLM retains usage for a request cancelled by chat deletion.
      rescue StandardError => error
        Rails.logger.error("Chat #{chat.id} failed: #{error.class.name}")
        Rails.logger.error(error.message) if error.is_a?(RubyLLM::ConfigurationError)
        text = error.is_a?(Stopped) ? error.message : "The answer could not be completed. Please try again later."
        chat.with_lock do
          # A new question may be accepted immediately after a final reply was
          # persisted. Do not overwrite that question's status with an older error.
          chat.update!(response_error: text) if chat.messages.where(role: :user).order(:id).last&.id == message_id
        end
      ensure
        chat.broadcast_response_update
      end
    end
  end
end
