require "test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::SoftDeletedChatJobsTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  setup do
    model = RubyLLM::ActiveRecord::Model.create!(
      model_id: "soft-delete-job-#{SecureRandom.hex(4)}",
      name: "Soft Delete Job",
      provider: "test",
      pricing: {}
    )
    @chat = users(:curator).chats.create!(name: "Deleted chat", model: model)
    @question = @chat.messages.create!(role: "user", content: "Do not process")
    @chat.soft_delete!
  end

  test "response jobs skip deleted chats" do
    with_openai_stubs(Faraday::Adapter::Test::Stubs.new) do
      assert_no_changes -> { @chat.reload.attributes } do
        assert_no_difference -> { @chat.messages.count } do
          Chats::ChatResponseJob.perform_now(@chat.id, @question.id)
          Chats::McpChatResponseJob.perform_now(@chat.id, @question.id)
        end
      end
      assert_empty @chat.ruby_llm_usages
    end
  end

  test "name job skips deleted chats" do
    assert_no_changes -> { @chat.reload.name } do
      Chats::ChatNameJob.perform_now(@chat.id, "Do not rename")
    end
  end
end
