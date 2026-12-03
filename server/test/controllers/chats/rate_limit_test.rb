require "test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::RateLimitControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include ChatsLlmHelpers

  setup do
    @previous_api_hmac_key = Constants::API_HMAC_KEY
    Constants.send(:remove_const, :API_HMAC_KEY)
    Constants.const_set(:API_HMAC_KEY, "test-api-hmac-key")
    @user = users(:curator)
    @api_key = ApiKey.create!(bearer: @user)
  end

  teardown do
    Constants.send(:remove_const, :API_HMAC_KEY)
    Constants.const_set(:API_HMAC_KEY, @previous_api_hmac_key)
  end

  test "submitted model and provider values cannot change the configured model" do
    post chats_root_path,
      params: { model: "arbitrary", chat: { prompt: "Hello", model: "arbitrary", provider: "bedrock" } },
      headers: authorization_headers

    assert_response :redirect
    chat = @user.chats.order(:id).last
    assert_equal Chats::Models::ANSWER, chat.model_id
    assert_equal Chats::Models::PROVIDER.to_s, chat.provider
  end

  private

  def authorization_headers
    { "Authorization" => "Bearer #{@api_key.token}" }
  end
end
