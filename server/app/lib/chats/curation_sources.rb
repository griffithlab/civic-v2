module Chats
  # Evidence belongs to a single question, including any parallel searches.
  class CurationSources
    NO_RESULTS = "No matching CIViC documents were found. Please try rephrasing your question."

    # A live broadcast renders one message without the rest of the transcript.
    def self.for_message(message)
      previous = message.chat.messages.where(id: ...message.id)
      question_id = previous.where(role: :user).maximum(:id)
      sources = new
      if question_id
        previous.where(role: :tool, id: question_id..).pluck(:content).each { |content| sources.add(content) }
      end
      sources
    end

    def initialize
      @documents = {}
      @searched = false
    end

    def add(content)
      @searched = true
      documents = JSON.parse(content.to_s)
      return unless documents.is_a?(Array)

      documents.each do |doc|
        next unless doc.is_a?(Hash) && doc["link"].is_a?(String) && doc["title"].is_a?(String)
        @documents[doc["link"]] = doc.slice("title", "link")
      end
    rescue JSON::ParserError
      # A failed tool can return plain text. It is not a source.
      nil
    end

    def searched?
      @searched
    end

    def empty?
      @documents.empty?
    end

    def find(link)
      return unless link.is_a?(String)
      @documents[link] || @documents[link.split("#", 2).first]
    end
  end
end
