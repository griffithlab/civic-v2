require "test_helper"

class Chats::MessageConcurrencyTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  # Separate connections must see committed records and contend on the real row
  # lock; transactional fixtures otherwise share a connection between threads.
  self.use_transactional_tests = false

  setup do
    @previous_api_hmac_key = Constants::API_HMAC_KEY
    Constants.send(:remove_const, :API_HMAC_KEY)
    Constants.const_set(:API_HMAC_KEY, "test-api-hmac-key")
    @api_key = ApiKey.create!(bearer: users(:curator))
    @chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
  end

  teardown do
    @chat.destroy!
    @api_key.destroy!
    Constants.send(:remove_const, :API_HMAC_KEY)
    Constants.const_set(:API_HMAC_KEY, @previous_api_hmac_key)
  end

  test "simultaneous submissions accept one question and preserve the other" do
    ready = Queue.new
    start = Queue.new
    path = chats_chat_messages_path(@chat)
    headers = { "Authorization" => "Bearer #{@api_key.token}", "Accept" => "text/vnd.turbo-stream.html" }
    threads = 2.times.map do |index|
      Thread.new do
        session = ActionDispatch::Integration::Session.new(Rails.application)
        ready << true
        start.pop
        session.post(path, params: { message: { content: "Question #{index}" } }, headers: headers)
        [ session.response.status, session.response.body, "Question #{index}" ]
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    responses = ActiveSupport::Dependencies.interlock.permit_concurrent_loads do
      threads.map do |thread|
        raise "Concurrent submission did not finish" unless thread.join(15)
        thread.value
      end
    end
    assert_equal [ 200, 409 ], responses.map(&:first).sort
    assert_equal 1, @chat.messages.where(role: :user).count
    assert_enqueued_jobs 1, only: Chats::ChatResponseJob
    rejected = responses.find { |status, _, _| status == 409 }
    assert_includes rejected[1], rejected[2]
  ensure
    threads&.each { |thread| thread.kill if thread.alive? }
  end
end
