require "test_helper"
require "tmpdir"
require_relative "../../support/chats_llm_helpers"

class Chats::IngestionTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  test "documentation embeds on import and update and skips unchanged content" do
    content = "Page title Navigation Guidance."
    vector = [ 1.0 ] + Array.new(1023, 0.0)
    inputs = []
    stubs = Faraday::Adapter::Test::Stubs.new
    2.times do
      stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do |env|
        inputs << JSON.parse(env.body).fetch("inputText")
        embedding_response(vector)
      end
    end
    Dir.mktmpdir do |directory|
      path = File.join(directory, "guide.html")
      File.write(path, "<html><head><title>Page title</title></head>\n<body><nav>Navigation</nav>\n<main>Guidance.</main></body></html>")
      with_bedrock_stubs(stubs) do
        assert_difference -> { Chats::Document.count }, 1 do
          capture_io { Chats::IngestReadTheDocs.call("#{directory}/") }
        end
        document = Chats::Document.find_by!(document_source: :read_the_docs, location: "guide.html")
        assert_equal content, document.content
        assert_equal Digest::MD5.hexdigest(content), document.content_hash
        assert_equal "guide", document.title
        assert_equal vector, document.embedding

        assert_no_changes -> { document.reload.attributes } do
          capture_io { Chats::IngestReadTheDocs.call("#{directory}/") }
        end

        File.write(path, "<html><body>Updated guidance.</body></html>")
        capture_io { Chats::IngestReadTheDocs.call("#{directory}/") }
        assert_equal "Updated guidance.", document.reload.content
        assert_equal Digest::MD5.hexdigest("Updated guidance."), document.content_hash
        assert_equal "guide", document.title
        assert_equal vector, document.embedding
      end
    end
    assert_equal [ content, "Updated guidance." ], inputs
  end

  test "failed embeddings leave existing documentation unchanged" do
    content = "Original guidance."
    document = Chats::Document.create!(document_source: :read_the_docs, location: "guide.html", title: "guide",
      content: content, content_hash: Digest::MD5.hexdigest(content), embedding: [ 1.0 ] + Array.new(1023, 0.0))
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") { raise Faraday::TimeoutError, "interrupted" }
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "guide.html"), "<html><body>Updated guidance.</body></html>")
      with_bedrock_stubs(stubs) do
        assert_no_changes -> { document.reload.attributes } do
          assert_raises(RubyLLM::ConnectionError) do
            capture_io { Chats::IngestReadTheDocs.call("#{directory}/") }
          end
        end
      end
    end
  end

  test "publications skip blank pages average text-page embeddings and skip reimporting by PubMed ID" do
    reader = Struct.new(:info, :pages).new({}, [
      Struct.new(:text).new(" \n\t"),
      Struct.new(:text).new("Publication  text.\n"),
      Struct.new(:text).new(""),
      Struct.new(:text).new("\nSecond page. "),
      Struct.new(:text).new("\n"),
    ])
    reads = 0
    reader_class = Class.new
    reader_class.define_singleton_method(:new) do |*|
      reads += 1
      reader
    end
    requests = 0
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      requests += 1
      assert_equal Chats::Models::METADATA, JSON.parse(env.body).fetch("model")
      responses_response(output: answer_output({ title: "Publication title" }.to_json), model: Chats::Models::METADATA)
    end
    inputs = []
    2.times do |index|
      stubs.post("/model/amazon.titan-embed-text-v2:0/invoke") do |env|
        inputs << JSON.parse(env.body).fetch("inputText")
        vector = Array.new(1024, 0.0)
        vector[index] = 1.0
        embedding_response(vector)
      end
    end
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "123.pdf"), "fixture")
      stub_const(PDF, :Reader, reader_class) do
        with_bedrock_stubs(stubs) do
          assert_difference -> { Chats::Document.count }, 1 do
            capture_io { Chats::IngestManuscripts.call(directory) }
            document = Chats::Document.find_by!(document_source: :publication, content_hash: "123")
            document.update!(location: "https://pubmed.ncbi.nlm.nih.gov/123/")
            capture_io { Chats::IngestManuscripts.call(directory) }
          end
        end
      end
    end
    document = Chats::Document.find_by!(document_source: :publication, content_hash: "123")
    assert_equal "Publication title", document.title
    assert_equal "Publication text.Second page.", document.content
    assert_equal [ 0.5, 0.5 ] + Array.new(1022, 0.0), document.embedding
    assert_equal [ "Publication text.", "Second page." ], inputs
    assert_equal 1, reads
    assert_equal 1, requests
  end

  %w[development production].each do |environment|
    test "#{environment} rejects textless PDFs before metadata or embedding requests" do
      [ [ {}, [ " \n\t", "" ] ], [ { Title: "Known title" }, [ " \n" ] ], [ {}, [] ] ].each do |info, texts|
        reader = Struct.new(:info, :pages).new(info, texts.map { |text| Struct.new(:text).new(text) })
        reader_class = Class.new
        reader_class.define_singleton_method(:new) { |*| reader }
        # Any attempted provider request fails because no HTTP calls are stubbed.
        stubs = Faraday::Adapter::Test::Stubs.new
        Dir.mktmpdir do |directory|
          File.write(File.join(directory, "456.pdf"), "fixture")
          stub_const(PDF, :Reader, reader_class) do
            with_llm_stubs(stubs, environment: environment) do
              assert_no_difference -> { Chats::Document.count } do
                error = nil
                capture_io do
                  error = assert_raises(ArgumentError) { Chats::IngestManuscripts.call(directory) }
                end
                assert_equal "PDF has no extractable text", error.message
              end
            end
          end
        end
      end
    end
  end

  private

  def embedding_response(vector)
    [ 200, { "Content-Type" => "application/json" }, { embedding: vector, inputTextTokenCount: 100 }.to_json ]
  end
end
