require "test_helper"
require "turbo/broadcastable/test_helper"
require_relative "../../support/chats_llm_helpers"

class Chats::ChatJobTest < ActiveSupport::TestCase
  include ChatsLlmHelpers
  include ActiveJob::TestHelper
  include Turbo::Broadcastable::TestHelper

  class DocumentationTool < RubyLLM::Tool
    description "Read a local documentation fixture"
    parameter :query, type: :string
    attr_accessor :on_call

    def execute(query:)
      on_call&.call
      [ { title: "Guide", link: "https://docs.civicdb.org/", contents: "Documentation for #{query}" } ].to_json
    end
  end

  setup do
    @document = create_searchable_document
    @chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    @message = @chat.messages.create!(role: :user, content: "Question")
  end

  test "unindexed documentation stops curation and naming without a provider request" do
    @document.update!(embedding: nil)
    with_bedrock_stubs(Faraday::Adapter::Test::Stubs.new) do
      Chats::ChatResponseJob.perform_now(@chat.id, @message.id)
      Chats::ChatNameJob.perform_now(@chat.id, @message.content)
    end
    assert_match(/no documents are indexed/, @chat.reload.response_error)
    refute @chat.response_pending?
    assert_empty @chat.ruby_llm_usages
    assert_equal [ @message ], @chat.messages.to_a
  end

  test "empty searches stop before a model can invent an answer" do
    tool = DocumentationTool.new
    def tool.execute(query:)
      "[]"
    end
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      responses_stream_response(env, output: [
        { type: "function_call", call_id: "empty", name: tool.name, arguments: { query: "missing" }.to_json },
      ])
    end
    stub_const(Chats, :SearchDocs, tool) do
      with_bedrock_stubs(stubs) { Chats::ChatResponseJob.perform_now(@chat.id, @message.id) }
    end
    assert_equal Chats::CurationSources::NO_RESULTS, @chat.reload.response_error
    assert_equal 1, @chat.ruby_llm_usages.count
    assert_equal "[]", @chat.messages.where(role: :tool).sole.content
    refute @chat.response_pending?
  end

  test "redelivery after completion does not create another answer or usage record" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      request = JSON.parse(env.body)
      assert_equal true, request.fetch("stream")
      refute request.key?("max_output_tokens")
      responses_stream_response(env, output: answer_output({ answer_text: "Answer", sources_cited: [] }.to_json))
    end
    with_bedrock_stubs(stubs) do
      2.times { Chats::ChatResponseJob.perform_now(@chat.id, @message.id) }
      assert_nil @chat.reload.response_error
      assert_equal 1, @chat.messages.where(role: "assistant").count
      assert_equal 1, @chat.ruby_llm_usages.count
      html = ApplicationController.render(partial: "chats/chats/response_status", locals: { chat: @chat })
      refute_includes html, "typing_placeholder"
    end
  end

  test "worker rechecks spending when a queued question starts" do
    @chat.ruby_llm_usages.create!(operation: "chat", provider: "bedrock", model: Chats::Models::ANSWER, status: "succeeded", total_cost: 10)
    with_bedrock_stubs(Faraday::Adapter::Test::Stubs.new) do
      Chats::ChatResponseJob.perform_now(@chat.id, @message.id)
    end
    assert_match(/usage limit/, @chat.reload.response_error)
    html = ApplicationController.render(partial: "chats/chats/response_status", locals: { chat: @chat })
    assert_includes html, "usage limit"
    refute_includes html, "typing_placeholder"
  end

  %w[development production].each do |environment|
    test "#{environment} stops before the next model request when a tool round exhausts the allowance" do
      @chat.ruby_llm_usages.create!(operation: "chat", provider: "bedrock", model: Chats::Models::ANSWER,
        status: "succeeded", total_cost: BigDecimal("9.999999"))
      assert Chats::RateLimit.check(@chat.user).allowed?
      tool = DocumentationTool.new
      requests = 0
      stubs = Faraday::Adapter::Test::Stubs.new
      path = environment == "production" ? "/openai/v1/responses" : "/v1/responses"
      stubs.post(path) do |env|
        requests += 1
        assert_equal 1, requests, "The final answer must not make another model request after exhausting the allowance"
        responses_stream_response(env, output: [
          { type: "function_call", call_id: "budget-tool", name: tool.name, arguments: { query: "documentation" }.to_json },
        ])
      end
      stub_const(Chats, :SearchDocs, tool) do
        with_llm_stubs(stubs, environment: environment) do
          Chats::ChatResponseJob.perform_now(@chat.id, @message.id)
        end
      end

      assert_equal 1, requests
      assert_equal 1, @chat.messages.where(role: :tool).count
      assert_equal 2, @chat.ruby_llm_usages.count
      assert_operator Chats::RateLimit.check(@chat.user).used_usd, :>=, 10
      assert_match(/usage limit/, @chat.reload.response_error)
      refute @chat.response_pending?
      refute @chat.messages.where(role: :assistant).where.missing(:ruby_llm_tool_calls).exists?
    end
  end

  test "redelivery leaves a claimed reply alone and answers once after the claim expires" do
    placeholder = @chat.messages.create!(role: :assistant, content: "")
    stubs = Faraday::Adapter::Test::Stubs.new
    requests = 0
    stubs.post("/v1/responses") do |env|
      requests += 1
      responses_stream_response(env, output: answer_output({ answer_text: "Recovered", sources_cited: [] }.to_json))
    end

    with_openai_stubs(stubs) do
      freeze_time do
        @chat.update!(claim_token: "other-worker", claimed_until: 45.seconds.from_now)
        assert_enqueued_with(job: Chats::ChatResponseJob, args: [ @chat.id, @message.id ], at: 1.minute.from_now) do
          Chats::ChatResponseJob.perform_now(@chat.id, @message.id)
        end
        assert_equal 0, requests
        assert_nil @chat.reload.response_error
        assert @chat.messages.exists?(placeholder.id)
      end

      travel 1.minute do
        perform_enqueued_jobs(only: Chats::ChatResponseJob)
        Chats::ChatResponseJob.perform_now(@chat.id, @message.id)
      end
      assert_equal 1, requests
      assert_nil @chat.reload.response_error
      refute @chat.response_pending?
      refute @chat.messages.exists?(placeholder.id)
      assert_equal 1, @chat.ruby_llm_usages.count
    end
  end

  test "another process claiming the chat just before completion does not trigger an answer error" do
    job = Chats::ChatResponseJob.new(@chat.id, @message.id)
    def job.answer(chat)
      chat.update!(claim_token: "other-worker", claimed_until: 45.seconds.from_now)
      super
    end
    with_openai_stubs(Faraday::Adapter::Test::Stubs.new) do
      assert_enqueued_with(job: Chats::ChatResponseJob, args: [ @chat.id, @message.id ]) { job.perform_now }
    end
    assert_nil @chat.reload.response_error
    assert @chat.response_pending?
    assert_empty @chat.ruby_llm_usages
  end

  test "redelivery resumes after persisted instructions and an abandoned empty placeholder" do
    @chat.messages.create!(role: :system, content: "Existing instructions")
    placeholder = @chat.messages.create!(role: :assistant, content: "")
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      refute JSON.parse(env.body).fetch("input").any? { |item| item["role"] == "assistant" }
      assert @chat.reload.response_pending?
      html = ApplicationController.render(partial: "chats/chats/response_status", locals: { chat: @chat })
      assert_includes html, "typing_placeholder"
      responses_stream_response(env, output: answer_output({ answer_text: "Recovered", sources_cited: [] }.to_json))
    end
    with_bedrock_stubs(stubs) { Chats::ChatResponseJob.perform_now(@chat.id, @message.id) }
    refute Chats::Message.exists?(placeholder.id)
    assert_nil @chat.reload.response_error
    assert_equal 1, @chat.messages.where(role: :assistant).count
    refute @chat.response_pending?
  end

  test "parallel tool calls persist both results and keep the question pending until the final answer" do
    tool = DocumentationTool.new
    barrier = Concurrent::CyclicBarrier.new(2)
    tool.on_call = -> do
      assert barrier.wait(5), "Both tool calls should start before either finishes"
      assert Chats::Chat.find(@chat.id).response_pending?
    end
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      responses_stream_response(env, output: %w[documentation publications].map do |query|
        { type: "function_call", call_id: "pending-#{query}", name: tool.name, arguments: { query: query }.to_json }
      end)
    end
    stubs.post("/openai/v1/responses") do |env|
      assert @chat.reload.response_pending?
      results = JSON.parse(env.body).fetch("input").select { |item| item["type"] == "function_call_output" }
      assert_equal %w[pending-documentation pending-publications], results.map { |item| item.fetch("call_id") }.sort
      responses_stream_response(env, output: answer_output({ answer_text: "Final answer", sources_cited: [] }.to_json))
    end
    streams = capture_turbo_stream_broadcasts([ @chat.user, @chat ]) do
      stub_const(Chats, :SearchDocs, tool) do
        with_bedrock_stubs(stubs) { Chats::ChatResponseJob.perform_now(@chat.id, @message.id) }
      end
    end
    assert_nil @chat.reload.response_error
    refute @chat.response_pending?
    assert_equal 2, @chat.messages.where(role: :tool).count
    assert_equal 2, @chat.ruby_llm_usages.count

    # A client subscribing after the placeholder was created must still see
    # both calls before either result, followed by the final response.
    transcript = streams.select { |stream| stream["target"] == "messages" }
    assert_equal %w[append append append append], transcript.map { |stream| stream["action"] }
    assert_equal 2, transcript.first.css("details").size
    assert_includes transcript.first.text, tool.name
    call_label = transcript.first.at_css("summary span").text
    refute_equal "Tool", call_label
    assert_equal [ call_label, call_label ], transcript[1..2].map { |stream| stream.at_css("summary span").text }
    assert_includes transcript.last.text, "Final answer"
    history = ApplicationController.render(partial: "chats/messages/list", locals: { chat: @chat })
    assert_equal Nokogiri::HTML.fragment(history).css(".message").drop(1).map { |node| node["id"] },
      transcript.map { |stream| stream.at_css(".message")["id"] }
  end

  test "unfinished rows stay hidden and later edits replace their existing message" do
    streams = capture_turbo_stream_broadcasts([ @chat.user, @chat ]) do
      @chat.messages.create!(role: :system, content: "Internal instructions")
      assistant = @chat.messages.create!(role: :assistant, content: "")
      history = ApplicationController.render(partial: "chats/messages/list", locals: { chat: @chat })
      assert_equal [ "message_#{@message.id}" ], Nokogiri::HTML.fragment(history).css(".message").map { |node| node["id"] }
      assistant.update!(content: "Answer", finish_reason: "stop")
      assistant.update!(content: "Corrected")
    end
    assert_equal %w[append replace], streams.map { |stream| stream["action"] }
    assert_equal streams.first.at_css(".message")["id"], streams.last["target"]
  end

  test "incomplete empty and malformed curation answers show errors without losing usage" do
    [ [ nil, "max_output_tokens" ], [ { answer_text: "Partial answer", sources_cited: [] }.to_json, "max_output_tokens" ],
      [ nil, nil ], [ "{", nil ], [ { answer_text: " ", sources_cited: [] }.to_json, nil ],
      [ { answer_text: "Answer", sources_cited: [ "invalid source" ] }.to_json, nil ],
      [ "Filtered answer", "content_filter" ] ].each_with_index do |(content, reason), index|
      @chat.update!(response_error: nil)
      question = index.zero? ? @message : @chat.messages.create!(role: :user, content: "Try again")
      stubs = Faraday::Adapter::Test::Stubs.new
      stubs.post("/openai/v1/responses") do |env|
        responses_stream_response(env, output: content ? answer_output(content) : [], reason: reason)
      end
      with_bedrock_stubs(stubs) do
        2.times { Chats::ChatResponseJob.perform_now(@chat.id, question.id) }
      end
      assert @chat.reload.response_error.present?, [ content, reason ].inspect
      assert_match(/length limit/, @chat.response_error) if reason == "max_output_tokens"
      refute @chat.response_pending?
      assert_equal index + 1, @chat.ruby_llm_usages.count
      assert @chat.cost.total.positive?
      html = ApplicationController.render(partial: "chats/chats/response_status", locals: { chat: @chat })
      assert_includes html, @chat.response_error
      refute_includes html, "typing_placeholder"
    end
  end

  test "finishing broadcasts only the submit button so a draft is not replaced" do
    @chat.update!(response_error: "Request failed")
    broadcasts = capture_turbo_stream_broadcasts([ @chat.user, @chat ]) { @chat.broadcast_response_update }
    assert_equal %w[response_status chat_send], broadcasts.map { |item| item["target"] }
    button = broadcasts.find { |item| item["target"] == "chat_send" }
    assert button.at_css("#chat_send[data-composer-target='send'][data-pending='false']")
  end

  test "a disconnected stream cannot publish an answer even when the text is valid JSON" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/v1/responses") do |env|
      output = answer_output({ answer_text: "Partial answer", sources_cited: [] }.to_json)
      responses_stream_response(env, output: output, disconnect: true)
    end
    with_openai_stubs(stubs) do
      2.times { Chats::ChatResponseJob.perform_now(@chat.id, @message.id) }
    end
    assert_match(/could not be completed/, @chat.reload.response_error)
    refute @chat.response_pending?
    refute @chat.messages.where(role: :assistant).exists?
    usage = @chat.ruby_llm_usages.sole
    assert_equal "failed", usage.status
    assert_nil usage.total_cost
    assert Chats::RateLimit.check(@chat.user).exceeded?
  end

  [
    [ "development", 429, { error: { code: "insufficient_quota", message: "Quota exhausted" } } ],
    [ "development", 524, { error: { message: "Gateway timeout" } } ],
    [ "production", 408, { message: "Request timeout" } ],
    [ "production", 424, { message: "Model error" } ],
  ].each do |environment, status, body|
    test "#{environment} records HTTP #{status} once without retrying the provider" do
      requests = 0
      stubs = Faraday::Adapter::Test::Stubs.new
      path = environment == "production" ? "/openai/v1/responses" : "/v1/responses"
      stubs.post(path) do
        requests += 1
        [ status, { "Content-Type" => "application/json" }, body.to_json ]
      end
      with_llm_stubs(stubs, environment: environment) do
        2.times { Chats::ChatResponseJob.perform_now(@chat.id, @message.id) }
      end
      assert_equal 1, requests
      assert_match(/could not be completed/, @chat.reload.response_error)
      refute @chat.response_pending?
      usage = @chat.ruby_llm_usages.sole
      assert_equal "failed", usage.status
      assert_equal 0, usage.total_cost
      assert Chats::RateLimit.check(@chat.user).allowed?
    end
  end

  test "failed billable attempt is recorded without automatic retries and shows an error" do
    requests = 0
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do
      requests += 1
      raise Faraday::TimeoutError, "fixture timeout"
    end
    with_bedrock_stubs(stubs) do
      Chats::ChatResponseJob.perform_now(@chat.id, @message.id)
      assert_match(/could not be completed/, @chat.reload.response_error)
      assert_equal 1, requests
      assert_equal "failed", @chat.ruby_llm_usages.sole.status
      assert Chats::RateLimit.check(@chat.user).exceeded?
    end
  end

  test "deletion while the provider responds retains the recorded usage" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/openai/v1/responses") do |env|
      @chat.soft_delete!
      responses_stream_response(env, output: answer_output({ answer_text: "Finished after deletion", sources_cited: [] }.to_json))
    end
    with_bedrock_stubs(stubs) do
      Chats::ChatResponseJob.perform_now(@chat.id, @message.id)
      assert @chat.reload.deleted?
      assert @chat.ruby_llm_usages.exists?
      assert @chat.cost.total.positive?
      assert Chats::RateLimit.check(@chat.user).used_usd.positive?
    end
  end
end
