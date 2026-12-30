require "faraday/adapter/test"

module ChatsLlmHelpers
  def create_searchable_document
    Chats::Document.create!(title: "Guide", content: "Curation guidance.", content_hash: "fixture",
      location: "guide.html", document_source: :read_the_docs, embedding: [ 1.0 ] + Array.new(1023, 0.0))
  end

  def with_chat_models(environment)
    # Evaluate the real environment choices without changing Rails.env or
    # duplicating application model IDs in fixtures. Tool threads share this scope.
    scope = Module.new
    scope.const_set(:Rails, Struct.new(:env).new(ActiveSupport::EnvironmentInquirer.new(environment)))
    path = Rails.root.join("app/lib/chats/models.rb")
    scope.module_eval(path.read, path.to_s)
    stub_const(Chats, :Models, scope::Chats::Models) { yield }
  end

  def with_bedrock_stubs(stubs)
    with_llm_stubs(stubs, environment: "production") { yield }
  end

  def with_openai_stubs(stubs)
    with_llm_stubs(stubs, environment: "development") { yield }
  end

  def with_llm_stubs(stubs, environment:)
    attributes = %i[faraday_adapter bedrock_credential_provider bedrock_region bedrock_mantle_api_base openai_api_key]
    previous = attributes.to_h { |name| [ name, RubyLLM.config.public_send(name) ] }
    RubyLLM.config.faraday_adapter = Class.new(Faraday::Adapter::Test) do
      define_method(:initialize) { |app, **options| super(app, stubs, **options, &nil) }
    end
    RubyLLM.config.bedrock_credential_provider = Aws::Credentials.new("TESTKEY", "test-secret", "test-session")
    RubyLLM.config.bedrock_region = "us-west-2"
    RubyLLM.config.bedrock_mantle_api_base = "https://bedrock-mantle.us-west-2.api.aws"
    RubyLLM.config.openai_api_key = "fixture-openai-key"
    RubyLLM.models.load_from_json
    with_chat_models(environment) { yield }
    stubs.verify_stubbed_calls
  ensure
    previous.each { |name, value| RubyLLM.config.public_send("#{name}=", value) }
  end

  def responses_response(output:, model: Chats::Models::ANSWER)
    [ 200, { "Content-Type" => "application/json" }, {
      id: "fixture-response", model: model, status: "completed", output: output,
      usage: { input_tokens: 100, output_tokens: 30, input_tokens_details: { cached_tokens: 20 }, output_tokens_details: { reasoning_tokens: 10 } }
    }.to_json ]
  end

  def responses_stream_response(env, output:, reason: nil, disconnect: false)
    response = JSON.parse(responses_response(output: output).last)
    response.merge!("status" => "incomplete", "incomplete_details" => { "reason" => reason }) if reason
    events = output.each_with_index.flat_map do |item, index|
      if item[:type] == "function_call"
        [ { type: "response.output_item.added", output_index: index, item: item.merge(arguments: "") },
          { type: "response.function_call_arguments.delta", output_index: index, delta: item[:arguments] } ]
      else
        item.fetch(:content).flat_map do |content|
          content.fetch(:text).scan(/.{1,16}/m).map do |delta|
            { type: "response.output_text.delta", output_index: index, content_index: 0, delta: delta }
          end
        end
      end
    end
    events << { type: "response.#{response.fetch('status')}", response: response } unless disconnect
    bytes = 0
    events.each do |event|
      chunk = "event: #{event.fetch(:type)}\ndata: #{event.to_json}\n\n"
      bytes += chunk.bytesize
      env.request.on_data.call(chunk, bytes)
    end
    [ 200, { "Content-Type" => "text/event-stream" }, "" ]
  end

  def answer_output(text)
    [ { type: "message", role: "assistant", content: [ { type: "output_text", text: text } ] } ]
  end
end
