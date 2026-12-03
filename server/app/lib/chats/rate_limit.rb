module Chats
  class RateLimit
    TOKEN_COLUMNS = %w[input_tokens output_tokens cache_read_tokens cache_write_tokens thinking_tokens].freeze

    Decision = Struct.new(:allowed, :exempt, :used_usd, :limit_usd, :period, :reset_at, :unpriced_usages, :unpriced_blocking_usages, keyword_init: true) do
      def allowed? = allowed
      def exceeded? = !allowed?
      def exempt? = exempt

      def message
        return if allowed?
        if unpriced_blocking_usages.positive?
          "Chat is temporarily unavailable because recent usage could not be priced. Please contact an administrator."
        elsif used_usd < limit_usd && reset_at
          "The last chat request failed before its cost could be confirmed. Please try again after #{I18n.l(reset_at, format: :long)}."
        elsif reset_at
          "You have reached the chat usage limit for this period. You can use chat again after #{I18n.l(reset_at, format: :long)}, or contact an administrator if you need access sooner."
        else
          "You have reached the chat usage limit for this period. Please contact an administrator if you need access sooner."
        end
      end
    end

    def self.check(user)
      config = Rails.application.config.x.chat_rate_limit
      period = config.period
      limit = BigDecimal(config.limit_usd.to_s)
      # Soft-deleted chats and attempts without a message still count. Sum the
      # recorded costs; never recalculate history using today's registry prices.
      usage = RubyLLM::ActiveRecord::Usage.where(
        chat_type: "Chats::Chat", chat_id: Chats::Chat.where(user_id: user.id).select(:id), operation: "chat"
      ).where("created_at > ?", period.ago).order(:created_at, :id)
        .select(:created_at, :total_cost, :status, *TOKEN_COLUMNS).to_a
      unknown = usage.select { |entry| entry.total_cost.nil? }
      retryable = unknown.select do |entry|
        entry.status.in?(%w[failed cancelled]) && entry.attributes.values_at(*TOKEN_COLUMNS).all?(&:nil?)
      end
      blocking = unknown.size - retryable.size
      retry_at = retryable.map { |entry| entry.created_at + config.failure_cooldown }.max
      retry_at = nil if retry_at && retry_at <= Time.current
      used = usage.sum(BigDecimal("0")) { |entry| entry.total_cost || 0 }
      exempt = user.chat_rate_limit_exempt?
      allowed = exempt || (blocking.zero? && retry_at.nil? && used < limit)
      remaining = used
      reset_at = retry_at
      unless allowed || blocking.positive? || used < limit
        usage.each do |entry|
          remaining -= entry.total_cost || 0
          if remaining < limit
            reset_at = [ reset_at, entry.created_at + period ].compact.max
            break
          end
        end
      end
      Decision.new(allowed: allowed, exempt: exempt, used_usd: used, limit_usd: limit,
        period: period, reset_at: blocking.zero? ? reset_at : nil,
        unpriced_usages: unknown.size, unpriced_blocking_usages: blocking)
    end
  end
end
