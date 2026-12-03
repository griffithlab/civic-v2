require "test_helper"

class Chats::MessagesHelperTest < ActionView::TestCase
  include Chats::MessagesHelper

  test "structured JSON renders the existing answer and safe sources instead of raw JSON" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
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
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER, chat_type: "mcp")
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
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    message = chat.messages.create!(role: "assistant", content: '{"answer_text":')
    html = ApplicationController.render(partial: "chats/messages/message", locals: { message: message })
    assert_includes html, "could not be formatted"
    refute_includes html, "answer_text"
  end

  test "typing stays below appended messages and survives instructions and reloads" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    chat.messages.create!(role: :user, content: "First question")
    chat.messages.create!(role: :system, content: "Instructions saved before the request")
    html = ApplicationController.render(template: "chats/chats/show", layout: false,
      assigns: { chat: chat, message: chat.messages.build })
    dom = Nokogiri::HTML.fragment(html)
    assert dom.at_css("#response_status #typing_placeholder")
    assert dom.at_css("#chat_send[disabled]")
    assert_nil dom.at_css("#messages #response_status")

    answer = chat.messages.create!(role: :assistant, finish_reason: "stop",
      content: { answer_text: "First answer", sources_cited: [] }.to_json)
    follow_up = chat.messages.create!(role: :user, content: "Second question")
    [ answer, follow_up ].each do |message|
      # Apply the actual message partials at the Turbo append target.
      dom.at_css("#messages").add_child(ApplicationController.render(partial: "chats/messages/message", locals: { message: message }))
    end
    dom.at_css("#response_status").replace(ApplicationController.render(partial: "chats/chats/response_status", locals: { chat: chat }))
    assert_equal [ "message_#{answer.id}", "message_#{follow_up.id}", "response_status" ],
      dom.css("#message_#{answer.id}, #message_#{follow_up.id}, #response_status").map { |node| node["id"] }
    assert dom.at_css("#typing_placeholder")

    reloaded = ApplicationController.render(template: "chats/chats/show", layout: false,
      assigns: { chat: chat.reload, message: chat.messages.build })
    assert Nokogiri::HTML.fragment(reloaded).at_css("#response_status #typing_placeholder")
  end
end
