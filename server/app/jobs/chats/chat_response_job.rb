module Chats
  class ChatResponseJob < ChatJob
    def answer(chat)
      chat.with_instructions(Chats::Constants::CHAT_INSTRUCTIONS)
        .with_tools(Chats::SearchDocs)
        .with_schema(Chats::ChatResponseSchema)
        .complete { |_chunk| }
    end

    def valid_answer?(response)
      value = response.parsed
      value.is_a?(Hash) && value["answer_text"].is_a?(String) && value["answer_text"].present? &&
        value["sources_cited"].is_a?(Array) && value["sources_cited"].all? do |source|
          source.is_a?(Hash) && source["title"].is_a?(String) && source["link"].is_a?(String)
        end
    end
  end
end
