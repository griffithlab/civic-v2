module Chats
  # Server-owned model choices shared by initialization, jobs and ingestion.
  module Models
    if Rails.env.staging? || Rails.env.production?
      PROVIDER = :bedrock
      PROTOCOL = :mantle_responses
      ANSWER = "openai.gpt-5.6-terra"
      TITLE = "openai.gpt-5.6-luna"
      EMBEDDING = "amazon.titan-embed-text-v2:0"
    else
      PROVIDER = :openai
      PROTOCOL = nil
      ANSWER = "gpt-5.6-terra"
      TITLE = "gpt-5.6-luna"
      EMBEDDING = "text-embedding-3-large"
    end
    METADATA = TITLE
  end
end
