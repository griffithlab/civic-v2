require "aws-sdk-core"

# Resolve lazily so boot and migrations do not contact instance metadata.
# The SDK provider refreshes temporary credentials when signing requests.
class BedrockCredentials
  def initialize(chain: Aws::CredentialProviderChain.new)
    @chain = chain
    @mutex = Mutex.new
  end

  def credentials
    provider = @mutex.synchronize { @provider ||= @chain.resolve }
    raise RubyLLM::ConfigurationError, "No AWS credentials are available for Bedrock" unless provider

    provider.credentials
  end
end

if Rails.env.staging? || Rails.env.production?
  RubyLLM.configure do |config|
    # Embeddings continue to use OpenAI until the document migration.
    config.openai_api_key = ENV["OPENAI_API_KEY"] || Rails.application.credentials.dig(:openai_api_key)
    config.bedrock_credential_provider = BedrockCredentials.new
    config.bedrock_region = ENV.fetch("AWS_REGION", "us-west-2")
    config.bedrock_mantle_api_base = "https://bedrock-mantle.#{config.bedrock_region}.api.aws/openai"
  end
else
  RubyLLM.configure do |config|
    config.openai_api_key = ENV["CIVIC_OPENAI_API_KEY"] || Rails.application.credentials.dig(:openai_api_key)
  end
end

Rails.application.reloader.to_prepare do
  RubyLLM.configure do |config|
    config.default_model = Chats::Models::ANSWER
    config.default_embedding_model = "text-embedding-3-large"
    config.max_retries = 0
  end
end
