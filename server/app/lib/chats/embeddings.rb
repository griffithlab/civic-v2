module Chats
  module Embeddings
    DIMENSIONS = 1024
    TITAN_MAX_CHARACTERS = 50_000

    def self.embed(text)
      raise ArgumentError, "Document has no source text" if text.blank?

      # Preserve whole inputs within Titan's character limit. Its separate
      # 8,192-token limit is checked by the provider, not estimated from characters.
      chunks = Models::PROVIDER == :bedrock ? text.scan(/.{1,#{TITAN_MAX_CHARACTERS}}/m) : [ text ]
      vectors = chunks.reject(&:blank?).flat_map { |chunk| embed_chunks(chunk) }
      average = vectors.transpose.map { |values| values.sum / vectors.size.to_f }
      magnitude = Math.sqrt(average.sum { |value| value**2 })
      raise RubyLLM::Error, "#{Models::PROVIDER} returned a zero embedding" if magnitude.zero?

      average.map { |value| value / magnitude }
    end

    def self.embed_chunks(text)
      options = Models::PROVIDER == :bedrock ? { normalize: true } : {}
      vector = RubyLLM.embed(text, model: Models::EMBEDDING, provider: Models::PROVIDER,
        dimensions: DIMENSIONS, provider_options: options).vectors
      unless vector.is_a?(Array) && vector.length == DIMENSIONS && vector.all? { |value| value.is_a?(Numeric) && value.finite? }
        raise RubyLLM::Error, "#{Models::PROVIDER} returned an invalid embedding"
      end
      [ vector ]
    rescue RubyLLM::ContextLengthExceededError, RubyLLM::BadRequestError => error
      raise unless text.length > 1 && (error.is_a?(RubyLLM::ContextLengthExceededError) || error.message.match?(/input(?: text)? is too long/i))

      # Only a confirmed length rejection warrants smaller inputs. Other
      # failures propagate so an interrupted rebuild can resume normally.
      midpoint = text.length / 2
      [ text[...midpoint], text[midpoint..] ].reject(&:blank?).flat_map { |chunk| embed_chunks(chunk) }
    end
    private_class_method :embed_chunks
  end
end
