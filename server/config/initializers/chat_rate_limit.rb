# frozen_string_literal: true

Rails.application.config.x.chat_rate_limit.period = 1.week
Rails.application.config.x.chat_rate_limit.limit_usd = 10
Rails.application.config.x.chat_rate_limit.failure_cooldown = 5.minutes
