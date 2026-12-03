module Chats
  class ChatJob < ::ApplicationJob
    private

    def configure_chat(chat)
      chat.with_model(Models::ANSWER, provider: Models::PROVIDER, protocol: Models::PROTOCOL)
        .with_tool_options(choice: :required, concurrency: true)
    end
  end
end
