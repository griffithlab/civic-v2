module Chats::MessagesHelper
  def chat_markdown(text)
    sanitize(Kramdown::Document.new(text.to_s).to_html,
      tags: %w[p br a strong em del code pre blockquote ul ol li h1 h2 h3 h4 hr table thead tbody tr th td],
      attributes: %w[href title])
  end

  def chat_answer(message, sources = nil)
    return { html: chat_markdown(message.content) } if message.chat.mcp?

    invalid = { error: "The answer could not be formatted. Please try again." }
    value = message.parsed
    return invalid unless value.is_a?(Hash) && value["answer_text"].is_a?(String) &&
      value["answer_text"].present? && value["sources_cited"].is_a?(Array)

    sources ||= Chats::CurationSources.for_message(message)
    return { error: Chats::CurationSources::NO_RESULTS } if sources.empty?

    html = chat_markdown(value["answer_text"])
    if Nokogiri::HTML.fragment(html).css("a[href]").any? { |link| !sources.find(link["href"]) }
      return { error: "The citations could not be verified. Please try again." }
    end

    citations = value["sources_cited"].filter_map do |source|
      sources.find(source["link"]) if source.is_a?(Hash)
    end
    { html: html, sources: citations.uniq }
  rescue JSON::ParserError
    invalid
  end

  def chat_source_url(value)
    uri = URI.parse(value.to_s)
    uri.to_s if %w[http https].include?(uri.scheme) && uri.host.present? && uri.userinfo.nil?
  rescue URI::InvalidURIError
    nil
  end

  def chat_tool_label(name)
    case name
    when "chats--search_docs" then "Curation document search"
    when "search_civic" then "CIViC search"
    when "get_variant_evidence" then "Variant evidence"
    when "get_variant_assertions" then "Variant assertions"
    else
      name.to_s.tr("-", "_").humanize.presence || "Tool"
    end
  end

  def chat_tool_content(content)
    JSON.pretty_generate(JSON.parse(content.to_s))
  rescue JSON::ParserError
    content.to_s
  end
end
