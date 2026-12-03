module Chats
  # Server-owned model choices shared by initialization, jobs and ingestion.
  module Models
    if Rails.env.staging? || Rails.env.production?
      PROVIDER = :bedrock
      PROTOCOL = :mantle_responses
      ANSWER = "openai.gpt-5.6-terra"
      TITLE = "openai.gpt-5.6-luna"
    else
      PROVIDER = :openai
      PROTOCOL = nil
      ANSWER = "gpt-5.6-terra"
      TITLE = "gpt-5.6-luna"
    end
    METADATA = TITLE
  end
end
