require "test_helper"

class Chats::RateLimitTest < ActiveSupport::TestCase
  setup do
    @user = users(:curator)
    @chat = @user.chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
  end

  test "counts recorded failed cancelled and soft-deleted usage without recalculating prices" do
    record_usage(2, status: "succeeded")
    record_usage(3, status: "failed")
    record_usage(5, status: "cancelled")
    @chat.soft_delete!
    decision = Chats::RateLimit.check(@user)
    assert decision.exceeded?
    assert_equal 10, decision.used_usd
    assert_equal 0, decision.unpriced_usages
  end

  test "failed unpriced requests cool down for five minutes without changing the ledger" do
    freeze_time do
      usage = record_usage(nil, status: "failed")
      decision = Chats::RateLimit.check(@user)
      assert decision.exceeded?
      assert_equal 1, decision.unpriced_usages
      assert_equal 5.minutes.from_now, decision.reset_at
      assert_match(/last chat request failed.*try again after/, decision.message)

      travel 5.minutes
      decision = Chats::RateLimit.check(@user)
      assert decision.allowed?
      assert_equal 1, decision.unpriced_usages
      assert_nil usage.reload.total_cost
      html = ApplicationController.render(template: "chats/chats/show", layout: false,
        assigns: { chat: @chat.reload, message: @chat.messages.build })
      refute_includes html, "Conversation cost"
    end
  end

  test "successful pending or token-bearing unpriced usage still blocks after the cooldown" do
    [ { status: "succeeded" }, { status: "pending" }, { status: "failed", input_tokens: 100 },
      { status: "cancelled", output_tokens: 0 }, { status: "failed", thinking_tokens: 10 } ].each do |attributes|
      usage = record_usage(nil, created_at: 6.minutes.ago, **attributes)
      decision = Chats::RateLimit.check(@user)
      assert decision.exceeded?, attributes.inspect
      assert_equal 1, decision.unpriced_blocking_usages
      assert_nil decision.reset_at
      assert_match(/usage could not be verified/, decision.message)
      usage.destroy!
    end
  end

  test "expired cancelled attempts do not bypass known spend and exemptions still apply" do
    record_usage(nil, status: "cancelled", created_at: 6.minutes.ago)
    assert Chats::RateLimit.check(@user).allowed?
    record_usage(10)
    decision = Chats::RateLimit.check(@user)
    assert decision.exceeded?
    assert_equal 10, decision.used_usd
    assert_equal 1, decision.unpriced_usages
    assert_match(/usage limit/, decision.message)

    @user.update!(chat_rate_limit_exempt: true)
    assert Chats::RateLimit.check(@user).allowed?
  end

  test "the most recent failed attempt extends cooldown across soft-deleted chats" do
    freeze_time do
      record_usage(nil, status: "failed", created_at: 4.minutes.ago)
      record_usage(nil, status: "cancelled", created_at: 1.minute.ago)
      @chat.soft_delete!
      decision = Chats::RateLimit.check(@user)
      assert_equal 4.minutes.from_now, decision.reset_at
      travel 1.minute
      assert Chats::RateLimit.check(@user).exceeded?
    end
  end

  test "empty assistant placeholders are not usage and exemptions retain accounting" do
    @chat.messages.create!(role: "assistant")
    assert Chats::RateLimit.check(@user).allowed?
    record_usage(12)
    @user.update!(chat_rate_limit_exempt: true)
    decision = Chats::RateLimit.check(@user)
    assert decision.allowed?
    assert decision.exempt?
    assert_equal 12, decision.used_usd
  end

  test "rolling boundary expires exactly at reset and ignores other users and operations" do
    travel_to Time.zone.local(2026, 9, 16, 12) do
      record_usage(6, created_at: 6.days.ago)
      record_usage(4, created_at: 1.day.ago)
      record_usage(100, created_at: 1.week.ago)
      record_usage(100, operation: "embedding")
      decision = Chats::RateLimit.check(@user)
      assert_equal 10, decision.used_usd
      assert_equal 1.day.from_now, decision.reset_at
      travel_to decision.reset_at
      assert Chats::RateLimit.check(@user).allowed?
    end
  end

  test "2.1 owner-only usage does not enter the conversation budget" do
    RubyLLM::ActiveRecord::Usage.create!(owner: @user, operation: "chat", provider: "openai",
      model: Chats::Models::TITLE, status: "succeeded", total_cost: 100)
    record_usage(2)
    decision = Chats::RateLimit.check(@user)
    assert decision.allowed?
    assert_equal 2, decision.used_usd
    assert_equal 0, decision.unpriced_usages
  end

  private

  def record_usage(cost, **attributes)
    @chat.ruby_llm_usages.create!({ operation: "chat", provider: "bedrock", model: Chats::Models::ANSWER,
      status: "succeeded", total_cost: cost }.merge(attributes))
  end
end
