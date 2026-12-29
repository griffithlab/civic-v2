require "test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::OpenaiTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  test "development curation retrieves its OpenAI corpus and records the answer and title" do
    stubs = Faraday::Adapter::Test::Stubs.new
    vector = [ 1.0 ] + Array.new(1023, 0.0)
    2.times do |index|
      stubs.post("/v1/embeddings") do |env|
        assert_openai(env)
        request = JSON.parse(env.body)
        assert_equal "text-embedding-3-large", request.fetch("model")
        assert_equal 1024, request.fetch("dimensions")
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
        location: "guide.html", document_source: :read_the_docs, embedding: Chats::Embeddings.embed("Curation guidance."))
      chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
      question = chat.messages.create!(role: :user, content: "How do I curate?")
      Chats::ChatResponseJob.perform_now(chat.id, question.id)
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
        assert_equal 1024, result.fetch(:embedding).size
      end
    end
  end

  test "OpenAI length errors split the full input and other errors propagate without retry" do
    text = "guidance\n" * 7000
    inputs = []
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/v1/embeddings") do |env|
      inputs << JSON.parse(env.body).fetch("input")
      [ 400, { "Content-Type" => "application/json" }, { error: { message: "This model's maximum context length is 8192 tokens, however you requested 9000 tokens", type: "invalid_request_error", code: nil } }.to_json ]
    end
    2.times do
      stubs.post("/v1/embeddings") do |env|
        inputs << JSON.parse(env.body).fetch("input")
        embedding_response
      end
    end
    with_openai_stubs(stubs) { assert_equal 1024, Chats::Embeddings.embed(text).size }
    assert_equal text, inputs.first # No Titan-specific 50,000-character pre-split.
    assert_equal text, inputs.drop(1).join
    assert_equal 3, inputs.size

    requests = 0
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/v1/embeddings") do
      requests += 1
      [ 401, { "Content-Type" => "application/json" }, { error: { message: "Invalid API key" } }.to_json ]
    end
    with_openai_stubs(stubs) do
      assert_raises(RubyLLM::UnauthorizedError) { Chats::Embeddings.embed(text) }
    end
    assert_equal 1, requests
  end

  private

  def assert_openai(env)
    assert_equal "api.openai.com", env.url.host
    assert_equal "Bearer fixture-openai-key", env.request_headers.fetch("Authorization")
  end

  def embedding_response(vector = [ 1.0 ] + Array.new(1023, 0.0))
    [ 200, { "Content-Type" => "application/json" }, { data: [ { embedding: vector, index: 0 } ],
      model: "text-embedding-3-large", usage: { prompt_tokens: 2, total_tokens: 2 } }.to_json ]
  end
end
