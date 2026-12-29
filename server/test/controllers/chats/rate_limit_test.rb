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

  test "blocks new chat creation when the user is over the limit" do
    with_chat_rate_limit(period: 1.week, limit_usd: 0) do
      assert_no_enqueued_jobs do
        assert_no_difference -> { Chats::Chat.count } do
          assert_no_difference -> { Chats::Message.count } do
            post chats_root_path,
              params: { chat: { prompt: "hello\nsecond line", chat_type: "curation" } },
              headers: authorization_headers
          end
        end
      end
    end

    assert_response :too_many_requests
    assert_match(/reached the chat usage limit/, response.body)
    assert_select "textarea[name='chat[prompt]'][data-controller='autosize']", text: "hello\nsecond line"
  end

  test "blocks existing chat message creation when the user is over the limit" do
    chat = @user.chats.create!(chat_type: "curation", model: create_model)

    with_chat_rate_limit(period: 1.week, limit_usd: 0) do
      assert_no_enqueued_jobs do
        assert_no_difference -> { Chats::Message.count } do
          post chats_chat_messages_path(chat),
            params: { message: { content: "hello" } },
            headers: authorization_headers
        end
      end
    end

    assert_response :too_many_requests
    assert_match(/reached the chat usage limit/, response.body)
    assert_select "textarea[name='message[content]']", text: "hello"
  end

  test "Turbo rejection retains the follow-up and does not enqueue work" do
    chat = @user.chats.create!(chat_type: "curation", model: create_model)

    with_chat_rate_limit(period: 1.week, limit_usd: 0) do
      assert_no_enqueued_jobs do
        assert_no_difference -> { Chats::Message.count } do
          post chats_chat_messages_path(chat),
            params: { message: { content: "Keep this question\nand this line" } },
            headers: authorization_headers.merge("Accept" => "text/vnd.turbo-stream.html")
        end
      end
    end

    assert_response :too_many_requests
    assert_select "turbo-stream[action='replace'][target='new_message']" do
      assert_select "#new_message > [role='alert'] + div textarea[data-composer-target='input']"
      assert_select "#chat_send[data-pending='false']"
      assert_select "template textarea[name='message[content]'][data-controller='autosize']", text: "Keep this question\nand this line"
    end
    assert_no_match(/typing_placeholder/, response.body)
  end

  test "allowed curation and MCP chats enqueue the correct response job" do
    { "curation" => Chats::ChatResponseJob, "mcp" => Chats::McpChatResponseJob }.each do |type, job_class|
      clear_enqueued_jobs
      with_chat_rate_limit(period: 1.week, limit_usd: 10) do
        assert_difference -> { @user.chats.count }, 1 do
          post chats_root_path,
            params: { chat: { prompt: "A #{type} question", chat_type: type } },
            headers: authorization_headers
        end
      end

      chat = @user.chats.order(:id).last
      assert_redirected_to chats_chat_path(chat)
      assert_equal "A #{type} question", chat.messages.last.content
      assert_enqueued_with(job: job_class, args: [ chat.id, chat.messages.last.id ])
      assert_enqueued_with(job: Chats::ChatNameJob, args: [ chat.id, "A #{type} question" ])
    end
  end

  test "allowed follow-ups enqueue one response without renaming" do
    chat = @user.chats.create!(chat_type: "mcp", model: create_model)

    with_chat_rate_limit(period: 1.week, limit_usd: 10) do
      assert_enqueued_jobs 1, only: Chats::McpChatResponseJob do
        assert_difference -> { chat.messages.count }, 1 do
          post chats_chat_messages_path(chat),
            params: { message: { content: "Follow up" } },
            headers: authorization_headers.merge("Accept" => "text/vnd.turbo-stream.html")
        end
      end
    end

    assert_response :success
    assert_enqueued_with(job: Chats::McpChatResponseJob, args: [ chat.id, chat.messages.last.id ])
    assert_enqueued_jobs 0, only: Chats::ChatNameJob
    assert_select "turbo-stream[action='replace'][target='new_message']"
  end

  test "an in-flight answer rejects overlapping questions and accepts the next after completion" do
    create_searchable_document
    chat = @user.chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    question = chat.messages.create!(role: :user, content: "First question")
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      assert chat.reload.response_pending?
      assert_no_enqueued_jobs do
        assert_no_difference -> { chat.messages.where(role: :user).count } do
          post chats_chat_messages_path(chat), params: { message: { content: "Keep this follow-up" } },
            headers: authorization_headers.merge("Accept" => "text/vnd.turbo-stream.html")
        end
      end
      assert_response :conflict
      assert_select "template textarea[name='message[content]']", text: "Keep this follow-up"
      assert_select "template #chat_send[disabled][data-pending='true']"
      responses_stream_response(env, output: answer_output({ answer_text: "First answer", sources_cited: [] }.to_json))
    end
    stubs.post("/openai/v1/responses") do |env|
      assert_includes env.body, "Keep this follow-up"
      responses_stream_response(env, output: answer_output({ answer_text: "Second answer", sources_cited: [] }.to_json))
    end

    with_bedrock_stubs(stubs) do
      Chats::ChatResponseJob.perform_now(chat.id, question.id)
      refute chat.reload.response_pending?
      assert_enqueued_with(job: Chats::ChatResponseJob) do
        post chats_chat_messages_path(chat), params: { message: { content: "Keep this follow-up" } },
          headers: authorization_headers.merge("Accept" => "text/vnd.turbo-stream.html")
      end
      assert_response :success
      follow_up = chat.messages.where(role: :user).order(:id).last
      Chats::ChatResponseJob.perform_now(chat.id, follow_up.id)
      assert_equal 2, chat.messages.where(role: :assistant).count
    end
  end

  test "HTML rejection preserves the question and a recorded failure permits a new submission" do
    chat = @user.chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    chat.messages.create!(role: :user, content: "Pending question")
    chat.messages.create!(role: :system, content: "Instructions")
    post chats_chat_messages_path(chat), params: { message: { content: "Keep this text" } }, headers: authorization_headers
    assert_response :conflict
    assert_select "textarea[name='message[content]']", text: "Keep this text"
    assert_select "#typing_placeholder"

    chat.update!(response_error: "The previous answer failed.")
    assert_enqueued_with(job: Chats::ChatResponseJob) do
      post chats_chat_messages_path(chat), params: { message: { content: "Keep this text" } }, headers: authorization_headers
    end
    assert_response :redirect
    assert_nil chat.reload.response_error
    assert_equal 2, chat.messages.where(role: :user).count
  end

  test "exempt users can start a chat when the limit is zero" do
    @user.update!(chat_rate_limit_exempt: true)

    with_chat_rate_limit(period: 1.week, limit_usd: 0) do
      assert_difference -> { @user.chats.count }, 1 do
        post chats_root_path,
          params: { chat: { prompt: "Allowed", chat_type: "curation" } },
          headers: authorization_headers
      end
    end

    assert_response :redirect
  end

  test "chat parameters cannot grant a quota exemption" do
    with_chat_rate_limit(period: 1.week, limit_usd: 0) do
      assert_no_enqueued_jobs do
        post chats_root_path,
          params: { chat: { prompt: "Bypass", chat_rate_limit_exempt: true } },
          headers: authorization_headers
      end
    end

    assert_response :too_many_requests
    refute @user.reload.chat_rate_limit_exempt?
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

  def with_chat_rate_limit(period:, limit_usd:)
    config = Rails.application.config.x.chat_rate_limit
    previous_period = config.period
    previous_limit_usd = config.limit_usd

    config.period = period
    config.limit_usd = limit_usd
    yield
  ensure
    config.period = previous_period
    config.limit_usd = previous_limit_usd
  end

  def create_model
    RubyLLM::ActiveRecord::Model.create!(
      model_id: "controller-rate-limit-#{SecureRandom.hex(4)}",
      name: "Controller Rate Limit",
      provider: "test",
      pricing: {}
    )
  end
end
