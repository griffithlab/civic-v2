class ApplicationController < ActionController::Base
  include Authentication
  include ActiveStorage::SetCurrent

  RATE_LIMIT_STORE = ActiveSupport::Cache.lookup_store(Rails.application.config.x.api_rate_limit_store)

  # sustained 3 req/s
  rate_limit to: 900, within: 5.minutes,
    store: RATE_LIMIT_STORE,
    scope: :api_requests,
    with: -> do
      if !signed_in?
        head 429
      end
    end
end
