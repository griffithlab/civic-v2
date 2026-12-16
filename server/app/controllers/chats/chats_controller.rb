module Chats
  class ChatsController < BaseController
    before_action :set_chat, only: [ :show, :sync, :update, :destroy, :share, :unshare ]

    def index
      @chats = current_user.chats.preload(:first_question).order(created_at: :desc)
    end

    def new
      @chat = Chats::Chat.new
      @chat_type = params[:chat_type] || "curation"
    end

    def create
      return unless prompt.present?

      decision = Chats::RateLimit.check(current_user)
      return render_rate_limited_new_chat(decision) if decision.exceeded?

      @chat = current_user.chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER, chat_type: chat_type)
      message = @chat.messages.create!(role: :user, content: prompt)
      enqueue_name if @chat.enqueue_response(message)

      redirect_to chats_chat_path(@chat)
    end

    def show
      @message = @chat.messages.build
    end

    def sync
      @question_id = @chat.messages.where(role: :user).maximum(:id)
    end

    def update
      @chat.update!(chat_params)
      @chat.broadcast_renamed
      head :ok
    end

    def destroy
      @chat.soft_delete!
      redirect_to new_chats_chat_path, notice: "Chat deleted."
    end

    def share
      @chat.make_public!
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to chats_chat_path(@chat), notice: "Chat shared." }
      end
    end

    def unshare
      @chat.make_private!
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to chats_chat_path(@chat), notice: "Chat unshared." }
      end
    end

    private

    def enqueue_name
      Chats::ChatNameJob.perform_later(@chat.id, prompt)
    rescue StandardError => error
      Rails.logger.warn("Could not queue chat naming: #{error.class.name}")
    end

    def set_chat
      @chat = current_user.chats.find(params[:id])
    end

    def chat_params
      params.require(:chat).permit(:name)
    end

    def prompt
      params[:chat][:prompt]
    end

    def chat_type
      type = params.dig(:chat, :chat_type)
      type.in?(Chats::Chat::CHAT_TYPES) ? type : "curation"
    end

    def render_rate_limited_new_chat(decision)
      @chat = Chats::Chat.new
      @chat.errors.add(:base, decision.message)
      @chat_type = chat_type

      render :new, status: :too_many_requests
    end
  end
end
