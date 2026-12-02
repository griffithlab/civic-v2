require "test_helper"

class Chats::MessagesHelperTest < ActionView::TestCase
  include Chats::MessagesHelper

  test "structured JSON renders the existing answer and safe sources instead of raw JSON" do
    chat = users(:curator).chats.create!(model: RubyLLM.config.default_model)
    message = chat.messages.create!(role: "assistant", content: {
      answer_text: "**Answer** [1](https://docs.civicdb.org/) <script>alert(1)</script>",
      sources_cited: [ { title: "CIViC documentation", link: "https://docs.civicdb.org/" }, { title: "Bad source", link: "javascript:alert(1)" } ],
    }.to_json)
    html = ApplicationController.render(partial: "chats/messages/message", locals: { message: message.reload })
    assert_includes html, "<strong>Answer</strong>"
    assert_includes html, "CIViC documentation"
    refute_includes html, "Bad source"
    refute_includes html, "<script>"
    refute_includes html, "sources_cited"
  end

  test "MCP markdown and non-JSON tool errors still render safely" do
    chat = users(:curator).chats.create!(model: RubyLLM.config.default_model, chat_type: "mcp")
    message = chat.messages.create!(role: "assistant", content: "**BRAF** <img src=x onerror=alert(1)>")
    html = ApplicationController.render(partial: "chats/messages/message", locals: { message: message })
    assert_includes html, "<strong>BRAF</strong>"
    refute_includes html, "<img"
    message = chat.messages.create!(role: "tool", content: "Lookup timed out <script>alert(1)</script>")
    html = ApplicationController.render(partial: "chats/messages/message", locals: { message: message })
    assert_includes html, "Lookup timed out"
    refute_includes html, "<script>"
  end

  test "malformed curation JSON is not exposed in the answer" do
    chat = users(:curator).chats.create!(model: RubyLLM.config.default_model)
    message = chat.messages.create!(role: "assistant", content: '{"answer_text":')
    html = ApplicationController.render(partial: "chats/messages/message", locals: { message: message })
    assert_includes html, "could not be formatted"
    refute_includes html, "answer_text"
  end
end
