require "test_helper"

class Chats::MessagesHelperTest < ActionView::TestCase
  include Chats::MessagesHelper

  test "structured JSON renders the existing answer and safe sources instead of raw JSON" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    chat.messages.create!(role: :user, content: "Question")
    chat.messages.create!(role: :tool, content: "[]")
    chat.messages.create!(role: :tool, content: [ { title: "CIViC documentation", link: "https://docs.civicdb.org/" } ].to_json)
    message = chat.messages.create!(role: "assistant", finish_reason: "stop", content: {
      answer_text: "**Answer** [1](https://docs.civicdb.org/#guide) <script>alert(1)</script>",
      sources_cited: [ { title: "Invented title", link: "https://docs.civicdb.org/" }, { title: "Bad source", link: "https://example.com" } ],
    }.to_json)
    html = ApplicationController.render(partial: "chats/messages/message", locals: { message: message.reload })
    assert_includes html, "<strong>Answer</strong>"
    assert_includes html, "CIViC documentation"
    refute_includes html, "Invented title"
    refute_includes html, "Bad source"
    refute_includes html, "<script>"
    refute_includes html, "sources_cited"
    dom = Nokogiri::HTML.fragment(html)
    assert_equal "Copy answer", dom.at_css("button[data-action='clipboard#copyAnswer']").text.strip
    assert dom.at_css("[data-clipboard-target='answer'] .sources-section a")
    assert_nil dom.at_css("[data-clipboard-target='answer'] button")
  end

  test "a saved answer cannot reuse a previous question's documents after an empty or failed search" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    source = { title: "Guide", link: "https://docs.civicdb.org/" }
    chat.messages.create!(role: :user, content: "First question")
    chat.messages.create!(role: :tool, content: [ source ].to_json)
    chat.messages.create!(role: :assistant, content: { answer_text: "Supported", sources_cited: [ source ] }.to_json)
    chat.messages.create!(role: :user, content: "Another question")
    chat.messages.create!(role: :tool, content: "[]")
    chat.messages.create!(role: :tool, content: "Search failed")
    message = chat.messages.create!(role: :assistant, finish_reason: "stop", content: {
      answer_text: "Invented quote [1](https://docs.civicdb.org/)",
      sources_cited: [ source ],
    }.to_json)
    html = ApplicationController.render(partial: "chats/messages/list", locals: { chat: chat })
    assert_includes html, "Supported"
    assert_equal 1, Nokogiri::HTML.fragment(html).css(".sources-section").size
    single = ApplicationController.render(partial: "chats/messages/message", locals: { message: message })
    refute_includes single, "Copy answer"
    [ html, single ].each do |rendered|
      assert_includes rendered, Chats::CurationSources::NO_RESULTS
      refute_includes rendered, "Invented quote"
    end
  end

  test "copy is only available on a completed answer and excludes other messages and metadata" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER, chat_type: "mcp")
    chat.messages.create!(role: :user, content: "Question")
    chat.messages.create!(role: :assistant, finish_reason: "max_tokens", content: "Interrupted")
    chat.messages.create!(role: :tool, content: "Raw results")
    answer = chat.messages.create!(role: :assistant, finish_reason: "stop",
      content: "[EID 1409](https://identifiers.org/civic.eid:1409) and [AID 275](https://civicdb.org/assertions/275)")
    dom = Nokogiri::HTML.fragment(ApplicationController.render(partial: "chats/messages/list", locals: { chat: chat }))
    assert_equal 1, dom.css("button[data-action='clipboard#copyAnswer']").size
    row = dom.at_css("#message_#{answer.id}")
    assert row.at_css("button[data-action='clipboard#copyAnswer']")
    copied = row.at_css("[data-clipboard-target='answer']")
    assert_equal "EID 1409 and AID 275", copied.text.strip
    assert_equal 2, copied.css("a[href]").size
    assert_empty copied.css("button, time, details")
  end

  test "empty composer starts disabled with shortcuts associated with the textarea" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    html = ApplicationController.render(partial: "chats/messages/form", locals: { chat: chat, message: chat.messages.build })
    dom = Nokogiri::HTML.fragment(html)
    assert dom.at_css("#new_message[data-controller='composer'] #chat_send[disabled][data-pending='false']")
    assert dom.at_css("textarea.peer[aria-describedby='chat_shortcuts'] + #chat_shortcuts")
    assert_equal "Enter to send · Shift+Enter for newline", dom.at_css("#chat_shortcuts").text
  end

  test "an inline citation must refer to a retrieved document" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER)
    chat.messages.create!(role: :user, content: "Question")
    chat.messages.create!(role: :tool, content: [ { title: "Guide", link: "https://docs.civicdb.org/" } ].to_json)
    message = chat.messages.create!(role: :assistant, content: {
      answer_text: "Invented quote [1](https://example.com/)",
      sources_cited: [],
    }.to_json)
    html = ApplicationController.render(partial: "chats/messages/message", locals: { message: message })
    assert_includes html, "citations could not be verified"
    refute_includes html, "Invented quote"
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
    assert_equal "Tool Result", Nokogiri::HTML.fragment(html).at_css("summary").css("span").map(&:text).join(" ")
    refute_includes html, "<script>"
  end

  test "collapsed calls and results keep the correct tool labels when parallel results arrive out of order" do
    chat = users(:curator).chats.create!(model: Chats::Models::ANSWER, provider: Chats::Models::PROVIDER, chat_type: "mcp")
    call = chat.messages.create!(role: :assistant, finish_reason: "tool_calls")
    assertions = chat.messages.create!(role: :tool, content: "First result")
    evidence = chat.messages.create!(role: :tool, content: "Second result")
    RubyLLM::ActiveRecord::ToolCall.create!(message: call, result: evidence, tool_call_id: "evidence",
      name: "get_variant_evidence", arguments: { query: "BRAF" })
    RubyLLM::ActiveRecord::ToolCall.create!(message: call, result: assertions, tool_call_id: "assertions",
      name: "get_variant_assertions", arguments: { query: "BRAF" })

    html = ApplicationController.render(partial: "chats/messages/list", locals: { chat: chat })
    dom = Nokogiri::HTML.fragment(html)
    assert_empty dom.css("details[open]")
    labels = dom.css("details summary").map { |summary| summary.css("span").map(&:text).join(" ") }
    assert_equal [ "Variant assertions Call", "Variant evidence Call" ], labels.first(2).sort
    assert_equal [ "Variant assertions Result", "Variant evidence Result" ], labels.drop(2)
    assert_includes dom.at_css("details").text, "BRAF"
    assert_equal "First result", dom.at_css("pre code").text
    assert_equal "Curation document search", chat_tool_label(Chats::SearchDocs.new.name)
    assert_equal "Gene summary", chat_tool_label("gene_summary")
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
