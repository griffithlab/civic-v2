require "test_helper"
require "open3"

class RubyLlmInitializerTest < ActiveSupport::TestCase
  test "environment configuration boots without resolving AWS credentials" do
    script = <<~'RUBY'
      require "active_support/all"
      require "ruby_llm"
      require "aws-sdk-core"
      module Rails
        def self.env = ActiveSupport::EnvironmentInquirer.new(ARGV.fetch(0))
        def self.application = self
        def self.reloader = self
        def self.to_prepare = yield
        def self.credentials
          { openai_api_key: "fixture-credential-key" }
        end
      end
      class Aws::CredentialProviderChain
        def resolve = raise("Boot must not resolve AWS credentials")
      end
      load "app/lib/chats/models.rb"
      load "config/initializers/ruby_llm.rb"
      RubyLLM.chat(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER, protocol: Chats::Models::PROTOCOL)
      key = RubyLLM.config.openai_api_key
      key = "[REDACTED]" unless [ nil, "fixture-credential-key", "fixture-env-key" ].include?(key)
      puts JSON.generate(provider: Chats::Models::PROVIDER, model: RubyLLM.config.default_model,
        title: Chats::Models::TITLE, metadata: Chats::Models::METADATA,
        embedding: RubyLLM.config.default_embedding_model, protocol: Chats::Models::PROTOCOL,
        aws: RubyLLM.config.bedrock_credential_provider&.class&.name,
        key: key, retries: RubyLLM.config.max_retries,
        mantle: RubyLLM.config.bedrock_mantle_api_base)
    RUBY
    %w[development test staging production].each do |environment|
      output, error, status = Open3.capture3({ "CIVIC_OPENAI_API_KEY" => nil, "OPENAI_API_KEY" => nil, "AWS_REGION" => "us-west-2" },
        RbConfig.ruby, "-rbundler/setup", "-e", script, environment, chdir: Rails.root.to_s)
      assert status.success?, error
      config = JSON.parse(output)
      assert_equal 0, config.fetch("retries")
      assert_equal config.fetch("title"), config.fetch("metadata")
      if %w[staging production].include?(environment)
        assert_equal "bedrock", config.fetch("provider")
        assert_equal "openai.gpt-5.6-terra", config.fetch("model")
        assert_equal "openai.gpt-5.6-luna", config.fetch("title")
        assert_equal "text-embedding-3-large", config.fetch("embedding")
        assert_equal "mantle_responses", config.fetch("protocol")
        assert_equal "BedrockCredentials", config.fetch("aws")
        assert_equal "fixture-credential-key", config.fetch("key")
        assert_equal "https://bedrock-mantle.us-west-2.api.aws/openai", config.fetch("mantle")
      else
        assert_equal "openai", config.fetch("provider")
        assert_equal "gpt-5.6-terra", config.fetch("model")
        assert_equal "gpt-5.6-luna", config.fetch("title")
        assert_equal "text-embedding-3-large", config.fetch("embedding")
        assert_nil config.fetch("protocol")
        assert_nil config.fetch("aws")
        assert_equal "fixture-credential-key", config.fetch("key")
      end
    end
    output, error, status = Open3.capture3({ "CIVIC_OPENAI_API_KEY" => "fixture-env-key", "OPENAI_API_KEY" => nil },
      RbConfig.ruby, "-rbundler/setup", "-e", script, "development", chdir: Rails.root.to_s)
    assert status.success?, error
    assert_equal "fixture-env-key", JSON.parse(output).fetch("key")

    # The production embedding credential stays on its existing path until commit 4.
    output, error, status = Open3.capture3({ "CIVIC_OPENAI_API_KEY" => "ignored-chat-key", "OPENAI_API_KEY" => "fixture-env-key", "AWS_REGION" => "us-east-1" },
      RbConfig.ruby, "-rbundler/setup", "-e", script, "production", chdir: Rails.root.to_s)
    assert status.success?, error
    config = JSON.parse(output)
    assert_equal "fixture-env-key", config.fetch("key")
    assert_equal "https://bedrock-mantle.us-east-1.api.aws/openai", config.fetch("mantle")
  end

  test "test boot does not install an AWS credential provider" do
    assert_nil RubyLLM.config.bedrock_credential_provider
  end

  test "boot does not resolve credentials and each request sees provider refreshes" do
    resolutions = 0
    requests = 0
    provider = Object.new
    provider.define_singleton_method(:credentials) do
      requests += 1
      Aws::Credentials.new("KEY#{requests}", "fixture-secret")
    end
    chain = Object.new
    chain.define_singleton_method(:resolve) do
      resolutions += 1
      provider
    end
    credentials = BedrockCredentials.new(chain: chain)
    assert_equal 0, resolutions
    assert_equal "KEY1", credentials.credentials.access_key_id
    assert_equal "KEY2", credentials.credentials.access_key_id
    assert_equal 1, resolutions
  end
end
