require "test_helper"
require "timeout"
require_relative "../../support/chats_llm_helpers"

class Chats::ChatJobConcurrencyTest < ActiveSupport::TestCase
  include ChatsLlmHelpers

  # Exercise separate PostgreSQL sessions against committed conversations.
  self.use_transactional_tests = false

  setup do
    @chats = []
    @threads = []
    @document = create_searchable_document
  end

  teardown do
    @threads.each do |thread|
      thread.kill if thread.alive?
      thread.join
    end
    @chats.each(&:destroy!)
    @document.destroy!
  end

  test "overlapping deliveries wait and recheck before answering the same question" do
    entered = Queue.new
    release = Queue.new
    requests = Queue.new
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/v1/responses") do |env|
      requests << true
      entered << true
      release.pop
      response(env)
    end

    with_openai_stubs(stubs) do
      chat, question = new_question
      first, first_pid = start_job(chat, question)
      Timeout.timeout(5) { entered.pop }
      second, second_pid = start_job(chat, question)
      refute_equal first_pid, second_pid

      Chats::Chat.uncached do
        Timeout.timeout(5) do
          loop do
            flunk "Duplicate delivery reached the provider" unless requests.size == 1
            waiting = Chats::Chat.connection_pool.with_connection do |connection|
              connection.select_value("SELECT EXISTS (SELECT 1 FROM pg_locks WHERE pid = #{second_pid} AND locktype = 'advisory' AND NOT granted)")
            end
            break if waiting
            sleep 0.01
          end
        end
      end

      release << true
      finish(first)
      finish(second)
      assert_equal 1, requests.size
      assert_equal 1, chat.messages.where(role: :assistant).count
      assert_equal 1, chat.ruby_llm_usages.count
      assert_nil chat.reload.response_error
    end
  ensure
    2.times { release << true }
  end

  test "different chats can generate answers concurrently" do
    barrier = Concurrent::CyclicBarrier.new(2)
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/v1/responses") do |env|
      assert barrier.wait(5), "Unrelated chats must not share an execution lock"
      response(env)
    end

    with_openai_stubs(stubs) do
      workers = 2.times.map do
        chat, question = new_question
        start_job(chat, question).first
      end
      workers.each { |worker| finish(worker) }
      @chats.each do |chat|
        assert_nil chat.reload.response_error
        assert_equal 1, chat.ruby_llm_usages.count
      end
    end
  end

  test "failed answers release the lock so another session can answer a follow-up" do
    stubs = Faraday::Adapter::Test::Stubs.new
    stubs.post("/v1/responses") { |env| responses_stream_response(env, output: [], reason: "max_output_tokens") }
    stubs.post("/v1/responses") { |env| response(env) }

    with_openai_stubs(stubs) do
      Chats::Chat.connection_pool.with_connection do |connection|
        chat, question = new_question
        worker, pid = start_job(chat, question)
        refute_equal connection.raw_connection.backend_pid, pid
        finish(worker)
        assert_match(/length limit/, chat.reload.response_error)

        chat.update!(response_error: nil)
        follow_up = chat.messages.create!(role: :user, content: "Try a shorter answer")
        Timeout.timeout(5) { Chats::ChatResponseJob.perform_now(chat.id, follow_up.id) }
        assert_nil chat.reload.response_error
        assert_equal 2, chat.ruby_llm_usages.count
      end
    end
  end

  private

  def new_question
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    @chats << chat
    [ chat, chat.messages.create!(role: :user, content: "Question") ]
  end

  def start_job(chat, question)
    started = Queue.new
    worker = Thread.new do
      Chats::Chat.connection_pool.with_connection do |connection|
        started << connection.raw_connection.backend_pid
        Chats::ChatResponseJob.perform_now(chat.id, question.id)
      end
    end
    @threads << worker
    [ worker, Timeout.timeout(5) { started.pop } ]
  end

  def finish(worker)
    ActiveSupport::Dependencies.interlock.permit_concurrent_loads do
      assert worker.join(10), "Response job did not finish"
      worker.value
    end
  end

  def response(env)
    responses_stream_response(env, output: answer_output({ answer_text: "Answer", sources_cited: [] }.to_json))
  end
end
