module Chats
  class MessagesController < BaseController
    before_action :set_chat

    def create
      return unless content.present?

      decision = Chats::RateLimit.check(current_user)
      return render_message_error(decision.message, status: :too_many_requests) if decision.exceeded?

      pending = @chat.with_lock do
        if @chat.response_pending?
          true
        else
          @chat.update!(response_error: nil)
          @message = @chat.messages.create!(role: :user, content: content)
          false
        end
      end
      return render_message_error("Please wait for the current answer before sending another question.", status: :conflict) if pending

      @chat.enqueue_response(@message)

      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to chats_chat_path(@chat) }
      end
    end

    private

    def set_chat
      @chat = current_user.chats.find(params[:chat_id])
    end

    def content
      params[:message][:content]
    end

    def render_message_error(text, status:)
      @message = @chat.messages.build(role: :user, content: content)
      @message.errors.add(:base, text)

      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: turbo_stream.replace(
            "new_message",
            partial: "chats/messages/form",
            locals: { chat: @chat, message: @message }
          ), status: status
        end
        format.html { render "chats/chats/show", status: status }
      end
    end
  end
end
