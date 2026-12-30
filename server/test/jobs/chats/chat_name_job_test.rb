require "test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::ChatNameJobTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  setup do
    create_searchable_document
    @chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
  end

  test "naming leaves the original name alone until an answer and skips an already named chat" do
    requests = 0
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      requests += 1
      refute JSON.parse(env.body).key?("max_output_tokens")
      assert_nil @chat.reload.name
      responses_response(output: answer_output("  Curation guidance  "), model: Chats::Models::TITLE)
    end
    with_bedrock_stubs(stubs) { 2.times { Chats::ChatNameJob.perform_now(@chat.id, "How do I curate?") } }
    assert_equal "Curation guidance", @chat.reload.name
    assert_equal 1, requests
  end

  test "a user choosing New chat during naming is not overwritten" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do
      @chat.update!(name: "New chat")
      responses_response(output: answer_output("Generated name"), model: Chats::Models::TITLE)
    end
    with_bedrock_stubs(stubs) { Chats::ChatNameJob.perform_now(@chat.id, "Question") }
    assert_equal "New chat", @chat.reload.name
  end

  test "an empty naming response does not store a blank name" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") { responses_response(output: [], model: Chats::Models::TITLE) }
    with_bedrock_stubs(stubs) { Chats::ChatNameJob.perform_now(@chat.id, "Question") }
    assert_nil @chat.reload.name
  end
end
