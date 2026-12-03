require "test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::OpenaiTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  test "development curation retrieves its OpenAI corpus and records the answer and title" do
    stubs = Faraday::Adapter::Test::Stubs.new
    vector = [ 1.0 ] + Array.new(3071, 0.0)
    2.times do |index|
      stubs.post("/v1/embeddings") do |env|
        assert_openai(env)
        request = JSON.parse(env.body)
        assert_equal "text-embedding-3-large", request.fetch("model")
        refute request.key?("dimensions")
        refute request.key?("normalize")
        assert_equal(index.zero? ? "Curation guidance." : "curation", request.fetch("input"))
        embedding_response(vector)
      end
    end
    stubs.post("/v1/responses") do |env|
      assert_openai(env)
      assert_equal "required", JSON.parse(env.body).fetch("tool_choice")
      responses_stream_response(env, output: [ { type: "function_call", call_id: "search", name: Chats::SearchDocs.new.name,
        arguments: { query: "curation" }.to_json } ])
    end
    stubs.post("/v1/responses") do |env|
      assert_openai(env)
      result = JSON.parse(env.body).fetch("input").find { |item| item["type"] == "function_call_output" }
      assert_includes result.fetch("output"), "Curation guidance."
      responses_stream_response(env, output: answer_output({ answer_text: "Guidance", sources_cited: [] }.to_json))
    end
    stubs.post("/v1/responses") do |env|
      assert_openai(env)
      assert_equal Chats::Models::TITLE, JSON.parse(env.body).fetch("model")
      responses_response(output: answer_output("Curation guidance"), model: Chats::Models::TITLE)
    end
    with_openai_stubs(stubs) do
      Chats::Document.create!(title: "Guide", content: "Curation guidance.", content_hash: "fixture",
        location: "guide.html", document_source: :read_the_docs, embedding: RubyLLM.embed("Curation guidance.").vectors)
      chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
      question = chat.messages.create!(role: :user, content: "How do I curate?")
      Chats::ChatResponseJob.perform_now(chat.id)
      assert_nil chat.reload.response_error
      assert_equal 2, chat.ruby_llm_usages.count
      assert chat.cost.total.positive?
      Chats::ChatNameJob.perform_now(chat.id, question.content)
      assert_equal "Curation guidance", chat.reload.name
    end
  end

  test "development manuscript metadata and page vectors both use OpenAI" do
    reader = Struct.new(:info, :pages).new({}, [ Struct.new(:text).new("Publication text.") ])
    reader_class = Class.new
    reader_class.define_singleton_method(:new) { |*| reader }
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/v1/responses") do |env|
      assert_openai(env)
      request = JSON.parse(env.body)
      assert_equal Chats::Models::METADATA, request.fetch("model")
      assert_equal "json_schema", request.dig("text", "format", "type")
      assert_includes request.fetch("input").to_json, "Publication text."
      refute_includes request.fetch("input").to_json, "input_file"
      responses_response(output: answer_output({ title: "Publication" }.to_json), model: Chats::Models::METADATA)
    end
    stubs.post("/v1/embeddings") { |env| assert_openai(env); embedding_response }
    stub_const(PDF, :Reader, reader_class) do
      with_openai_stubs(stubs) do
        result = Chats::IngestManuscripts.process_pdf("fixture.pdf")
        assert_equal "Publication", result.fetch(:title)
        assert_equal "Publication text.", result.fetch(:text)
        assert_equal 3072, result.fetch(:embedding).size
      end
    end
  end

  private

  def assert_openai(env)
    assert_equal "api.openai.com", env.url.host
    assert_equal "Bearer fixture-openai-key", env.request_headers.fetch("Authorization")
  end

  def embedding_response(vector = [ 1.0 ] + Array.new(3071, 0.0))
    [ 200, { "Content-Type" => "application/json" }, { data: [ { embedding: vector, index: 0 } ],
      model: "text-embedding-3-large", usage: { prompt_tokens: 2, total_tokens: 2 } }.to_json ]
  end
end
