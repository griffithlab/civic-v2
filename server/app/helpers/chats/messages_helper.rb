module Chats::MessagesHelper
  def chat_markdown(text)
    sanitize(Kramdown::Document.new(text.to_s).to_html,
      tags: %w[p br a strong em del code pre blockquote ul ol li h1 h2 h3 h4 hr table thead tbody tr th td],
      attributes: %w[href title])
  end

  def structured_chat_answer(message)
    return unless message.chat.curation? && message.content.present?

    value = message.parsed
    value if value.is_a?(Hash) && value["answer_text"].is_a?(String) && value["sources_cited"].is_a?(Array)
  rescue JSON::ParserError
    nil
  end

  def chat_source_url(value)
    uri = URI.parse(value.to_s)
    uri.to_s if %w[http https].include?(uri.scheme) && uri.host.present? && uri.userinfo.nil?
  rescue URI::InvalidURIError
    nil
  end

  def chat_tool_content(content)
    JSON.pretty_generate(JSON.parse(content.to_s))
  rescue JSON::ParserError
    content.to_s
  end
end
