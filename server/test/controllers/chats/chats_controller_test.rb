require "test_helper"

class Chats::ChatsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @previous_api_hmac_key = Constants::API_HMAC_KEY
    Constants.send(:remove_const, :API_HMAC_KEY)
    Constants.const_set(:API_HMAC_KEY, "test-api-hmac-key")
    @user = users(:curator)
    @api_key = ApiKey.create!(bearer: @user)
    @model = create_model
  end

  teardown do
    Constants.send(:remove_const, :API_HMAC_KEY)
    Constants.const_set(:API_HMAC_KEY, @previous_api_hmac_key)
  end

  test "an unnamed chat uses its first question until a title is assigned" do
    chat = @user.chats.create!(model: @model, chat_type: "curation")
    chat.messages.create!(role: :system, content: "Instructions")
    chat.messages.create!(role: :user, content: "  Where\n  can I find   " + "the curation guide? " * 5)
    chat.messages.create!(role: :user, content: "Later question")
    title = chat.display_name
    assert_equal 60, title.length
    assert_match(/\AWhere can I find the curation guide.*…\z/, title)
    assert_nil chat.name

    get chats_chat_path(chat), headers: authorization_headers
    assert_response :success
    assert_select "#chat_header_name", text: title
    assert_select "#sidebar_chat_#{chat.id}", text: /Where can I find/
    assert_select "#chat_mode_#{chat.id}", text: "Curator Help"
    assert_select "title", text: title
    assert_select "#chat_usage", count: 0
    refute_includes response.body, "Conversation cost"

    get chats_root_path, headers: authorization_headers
    assert_select "#index_chat_#{chat.id}", text: /Where can I find/
    chat.update!(name: "My own title")
    assert_equal "My own title", chat.display_name
  end

  test "the header identifies the chat mode and sharing changes update it immediately" do
    chat = @user.chats.create!(model: @model, chat_type: "mcp", name: "Variant question")
    get chats_chat_path(chat), headers: authorization_headers
    assert_select "#chat_mode_#{chat.id}", text: "Knowledge"
    headers = authorization_headers.merge("Accept" => "text/vnd.turbo-stream.html")
    post share_chats_chat_path(chat), headers: headers
    assert_select "turbo-stream[target='chat_mode_#{chat.id}'] span", text: "Public"

    get shared_chat_path(chat.reload.public_id)
    assert_response :success
    assert_select "main h1", text: chat.name
    assert_select "main", text: /Knowledge/
    assert_select "#chat_usage", count: 0

    delete unshare_chats_chat_path(chat), headers: headers
    assert_select "turbo-stream[target='chat_mode_#{chat.id}'] #chat_mode_#{chat.id}", text: "Knowledge"
  end

  test "connecting after a fast job catches up the latest turn and controls without replacing a draft" do
    chat = @user.chats.create!(model: @model, chat_type: "mcp")
    chat.messages.create!(role: :user, content: "Earlier")
    chat.messages.create!(role: :assistant, content: "Earlier reply", finish_reason: "stop")
    question = chat.messages.create!(role: :user, content: "Latest")
    get chats_chat_path(chat), headers: authorization_headers
    assert_select "turbo-cable-stream-source[data-controller='chat-sync'][data-chat-sync-pending-value='true']"
    assert_select "#chat_send[disabled][data-pending='true']"

    call = chat.messages.create!(role: :assistant, finish_reason: "tool_calls")
    result = chat.messages.create!(role: :tool, content: "Retrieved data")
    RubyLLM::ActiveRecord::ToolCall.create!(message: call, result: result, tool_call_id: "search",
      name: "search_civic", arguments: { query: "BRAF" })
    answer = chat.messages.create!(role: :assistant, content: "Latest reply", finish_reason: "stop")
    headers = authorization_headers.merge("Accept" => "text/vnd.turbo-stream.html")
    get sync_chats_chat_path(chat), headers: headers
    assert_response :success
    assert_select "turbo-stream[action='append'][target='messages'] .message" do |rows|
      assert_equal [ question, call, result, answer ].map { |row| "message_#{row.id}" }, rows.map { |row| row["id"] }
    end
    assert_select "turbo-stream[target='chat_send'] #chat_send[data-pending='false']"
    assert_select "turbo-stream[target='response_status'] #typing_placeholder", count: 0
    assert_select "turbo-stream[target='chat_usage']", count: 0
    assert_select "textarea", count: 0

    chat.update!(response_error: "No documents are indexed.")
    get sync_chats_chat_path(chat), headers: headers
    assert_select "turbo-stream[target='response_status']", text: /No documents are indexed/
    chat.soft_delete!
    get sync_chats_chat_path(chat), headers: headers
    assert_response :not_found
  end

  test "destroy soft deletes the chat while retaining its messages" do
    chat = @user.chats.create!(name: "Chat to delete", model: @model)
    message = chat.messages.create!(role: "user", content: "Retain me")

    assert_no_difference -> { Chats::Chat.count } do
      assert_no_difference -> { Chats::Message.count } do
        delete chats_chat_path(chat), headers: authorization_headers
      end
    end

    assert_redirected_to new_chats_chat_path
    assert chat.reload.deleted?
    assert Chats::Message.exists?(message.id)
    refute @user.chats.reload.exists?(chat.id)

    get chats_root_path, headers: authorization_headers
    assert_response :success
    refute_includes response.body, "Chat to delete"

    get chats_chat_path(chat), headers: authorization_headers
    assert_response :not_found

    assert_no_enqueued_jobs do
      assert_no_difference -> { Chats::Message.count } do
        post chats_chat_messages_path(chat),
          params: { message: { content: "Do not add me" } },
          headers: authorization_headers
      end
    end
    assert_response :not_found
  end

  test "destroy revokes public sharing" do
    chat = @user.chats.create!(name: "Shared chat", model: @model)
    chat.make_public!
    public_id = chat.public_id

    delete chats_chat_path(chat), headers: authorization_headers

    chat.reload
    refute chat.is_public?
    assert_nil chat.public_id
    refute Chats::Chat.publicly_shared.exists?(chat.id)

    get shared_chat_path(public_id)
    assert_redirected_to root_path
  end

  test "failed or aborted response enqueue keeps the question and shows a recoverable error" do
    [ true, false ].each do |raises|
      failing_job = Class.new
      failing_job.define_singleton_method(:perform_later) do |*|
        raise ActiveJob::EnqueueError, "fixture queue failure" if raises
        false
      end
      stub_const(Chats, :ChatResponseJob, failing_job) do
        assert_no_enqueued_jobs do
          assert_difference -> { @user.chats.count }, 1 do
            post chats_root_path, params: { chat: { prompt: "Keep this question" } }, headers: authorization_headers
          end
        end
      end
      chat = @user.chats.order(:id).last
      assert_redirected_to chats_chat_path(chat)
      assert_equal "Keep this question", chat.messages.sole.content
      assert_equal "Your question could not be queued. Please try again.", chat.response_error
      refute chat.response_pending?
      get chats_chat_path(chat), headers: authorization_headers
      assert_response :success
      assert_select "#response_status", text: /could not be queued/
      assert_select "#chat_send[disabled][data-pending='false']"
    end
  end

  test "naming enqueue failure does not lose the queued response or question" do
    failing_job = Class.new
    failing_job.define_singleton_method(:perform_later) { |*| raise ActiveJob::EnqueueError, "fixture naming failure" }
    stub_const(Chats, :ChatNameJob, failing_job) do
      assert_enqueued_jobs 1, only: Chats::ChatResponseJob do
        post chats_root_path, params: { chat: { prompt: "Answer this question" } }, headers: authorization_headers
      end
    end
    chat = @user.chats.order(:id).last
    assert_redirected_to chats_chat_path(chat)
    assert_equal "Answer this question", chat.messages.sole.content
    assert_nil chat.response_error
    assert chat.response_pending?
    assert_enqueued_with(job: Chats::ChatResponseJob, args: [ chat.id, chat.messages.sole.id ])
  end

  private

  def authorization_headers
    { "Authorization" => "Bearer #{@api_key.token}" }
  end

  def create_model
    RubyLLM::ActiveRecord::Model.create!(
      model_id: "soft-delete-controller-#{SecureRandom.hex(4)}",
      name: "Soft Delete Controller",
      provider: "test",
      pricing: {}
    )
  end
end
