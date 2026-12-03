require "test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::EmbeddingsTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  test "search returns embedded source documents and skips missing vectors" do
    first = document("Curation guidance.")
    second = document("Publication guidance. " * 100, location: "publication.html")
    first.update!(embedding: [ 1.0 ] + Array.new(1023, 0.0))

    partial = Faraday::Adapter::Test::Stubs.new
    partial.post("/model/amazon.titan-embed-text-v2:0/invoke") { embedding_response }
    with_bedrock_stubs(partial) do
      results = JSON.parse(Chats::SearchDocs.new.call(query: "guidance"))
      assert_equal [ first.content ], results.map { |result| result.fetch("contents") }
    end

    second.update!(embedding: [ 1.0 ] + Array.new(1023, 0.0))

    query = Faraday::Adapter::Test::Stubs.new
    query.post("/model/amazon.titan-embed-text-v2:0/invoke") { embedding_response }
    with_bedrock_stubs(query) do
      results = JSON.parse(Chats::SearchDocs.new.call(query: "guidance"))
      assert_equal "Curation", results.first.fetch("title")
      assert_equal "#{Chats::Constants::DOCS_URL_PREFIX}curation.html", results.first.fetch("link")
      assert_equal [ first.content, second.content ], results.map { |result| result.fetch("contents") }
    end
  end

  test "inputs that fit remain whole including Unicode and newlines" do
    text = "α curation\n\n" * 250
    inputs = []
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do |env|
      inputs << JSON.parse(env.body).fetch("inputText")
      embedding_response
    end
    with_bedrock_stubs(stubs) do
      assert_equal [ 1.0 ] + Array.new(1023, 0.0), Chats::Embeddings.embed(text)
      assert_equal [ text ], inputs
    end
    assert_raises(ArgumentError) { Chats::Embeddings.embed(" ") }
  end

  test "only inputs over Titan's character limit are split before sending" do
    text = "α curation\n\n" * 5000
    inputs = []
    stubs = Faraday::Adapter::Test::Stubs.new
    2.times do |index|
      stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do |env|
        inputs << JSON.parse(env.body).fetch("inputText")
        vector = Array.new(1024, 0.0)
        vector[index] = 1.0
        embedding_response(vector)
      end
    end
    with_bedrock_stubs(stubs) do
      vector = Chats::Embeddings.embed(text)
      assert_equal text, inputs.join
      assert_equal [ 50_000, text.length - 50_000 ], inputs.map(&:length)
      assert inputs.all?(&:valid_encoding?)
      assert_in_delta 1.0, vector.sum { |value| value**2 }, 0.000001
      assert_in_delta vector[0], vector[1], 0.000001
    end
  end

  test "a token length rejection splits the full input without dropping text" do
    text = "α guidance\n" * 1000
    [ "Too many input tokens: maximum 8192", "Input is too long for requested model." ].each do |message|
      inputs = []
      stubs = Faraday::Adapter::Test::Stubs.new
      stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do |env|
        inputs << JSON.parse(env.body).fetch("inputText")
        [ 400, { "Content-Type" => "application/json" }, { message: message }.to_json ]
      end
      2.times do
        stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do |env|
          inputs << JSON.parse(env.body).fetch("inputText")
          embedding_response
        end
      end
      with_bedrock_stubs(stubs) do
        assert_equal 1024, Chats::Embeddings.embed(text).size
        assert_equal 3, inputs.size
        assert_equal text, inputs.first
        assert_equal text, inputs.drop(1).join
        assert inputs.drop(1).all? { |input| input.length < text.length && input.valid_encoding? }
      end
    end
  end

  test "unrelated provider errors are not split or retried" do
    requests = 0
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do
      requests += 1
      [ 400, { "Content-Type" => "application/json" }, { message: "Invalid dimensions" }.to_json ]
    end
    with_bedrock_stubs(stubs) do
      assert_raises(RubyLLM::BadRequestError) { Chats::Embeddings.embed("Curation guidance") }
      assert_equal 1, requests
    end
  end

  test "search returns an empty result when no embeddings are available" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") { embedding_response }
    with_bedrock_stubs(stubs) do
      assert_equal [], JSON.parse(Chats::SearchDocs.new.call(query: "guidance"))
      document("Not embedded yet")
      assert_equal [], JSON.parse(Chats::SearchDocs.new.call(query: "guidance"))
    end
  end

  private

  def document(content, location: "curation.html")
    Chats::Document.create!(title: "Curation", content: content, location: location,
      document_source: :read_the_docs, content_hash: Digest::SHA256.hexdigest(content))
  end

  def embedding_response(vector = [ 1.0 ] + Array.new(1023, 0.0))
    [ 200, { "Content-Type" => "application/json" }, { embedding: vector, inputTextTokenCount: 100 }.to_json ]
  end
end
