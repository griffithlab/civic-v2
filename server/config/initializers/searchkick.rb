Searchkick.queue_name = :default

# Local development uses OpenSearch; CI and deployed servers use Elasticsearch.
backend = ENV.fetch("SEARCH_BACKEND", Rails.env.development? ? "opensearch" : "elasticsearch")
unless %w[elasticsearch opensearch].include?(backend)
  raise ArgumentError, "SEARCH_BACKEND must be elasticsearch or opensearch"
end
Searchkick.client_type = backend.to_sym
Searchkick.client_options[:adapter] = :typhoeus
