RubyLLM.configure do |config|
  config.openai_api_key = ENV["OPENAI_API_KEY"] || Rails.application.credentials.dig(:openai_api_key)
  config.default_embedding_model = "text-embedding-3-large"
  # this will not work until https://github.com/crmne/ruby_llm/pull/677 is merged.
  # fall back to openai embeddings for now
  # config.default_embedding_model = "amazon.titan-embed-text-v2:0"

  if Rails.env.production? || Rails.env.staging?
    config.bedrock_region = ENV.fetch("AWS_REGION", "us-west-2")
    config.default_model = "global.anthropic.claude-sonnet-4-6"
    Rails.application.config.using_bedrock = true
  else
    Rails.application.config.using_bedrock = false
    config.default_model = "gpt-5.4"
  end
end

# Load the bundled model registry without querying the database during boot.
RubyLLM.models.load_from_json
