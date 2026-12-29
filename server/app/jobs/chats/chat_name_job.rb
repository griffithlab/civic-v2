module Chats
  class ChatNameJob < ChatJob
    def perform(chat_id, content)
      chat = Chats::Chat.active.find_by(id: chat_id)
      return unless chat && chat.name.nil?
      return if chat.curation? && !Document.searchable.exists?

      response = RubyLLM.chat(model: Models::TITLE, provider: Models::PROVIDER, protocol: Models::PROTOCOL)
        .ask(
          "Generate a short, concise name (maximum 6 words) for a chat conversation " \
          "that starts with the following message. Respond with ONLY the name, no quotes " \
          "or punctuation:\n\n#{content}"
        )

      name = response.content.to_s.strip
      return if name.blank?
      return unless Chats::Chat.active.where(id: chat.id, name: nil).update_all(name: name) == 1
      chat.reload

      chat.broadcast_renamed
    rescue StandardError => error
      Rails.logger.warn("Chat naming failed for #{chat_id}: #{error.class.name}")
      Rails.logger.warn(error.message) if error.is_a?(RubyLLM::ConfigurationError)
    end
  end
end
