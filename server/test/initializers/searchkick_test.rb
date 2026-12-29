require "test_helper"
require "open3"

class SearchkickInitializerTest < ActiveSupport::TestCase
  test "environment defaults select the matching client when both gems are loaded" do
    %w[development test staging production].each do |environment|
      backend = environment == "development" ? "opensearch" : "elasticsearch"
      assert_client(environment, backend: backend)
    end
  end

  test "backend override uses its own URL and the Faraday Typhoeus adapter" do
    assert_client("test", backend: "opensearch", override: "opensearch")
    assert_client("development", backend: "elasticsearch", override: "elasticsearch")
  end

  test "invalid backend fails at boot" do
    _output, error, status = run_initializer("production", "elasticsearch", "elasticserch")
    refute status.success?
    assert_includes error, "SEARCH_BACKEND must be elasticsearch or opensearch"
  end

  private

  def assert_client(environment, backend:, override: nil)
    output, error, status = run_initializer(environment, backend, override)
    assert status.success?, error
    result = JSON.parse(output)
    expected_class = backend == "opensearch" ? "OpenSearch::Client" : "Elasticsearch::Client"
    assert_equal expected_class, result.fetch("client")
    assert_equal "default", result.fetch("queue")
    assert_equal [ "BRAF" ], result.fetch("hits").map { |hit| hit.fetch("_id") }
    requests = result.fetch("requests")
    assert requests.all? { |request| request.fetch("url").start_with?("http://#{backend}.example.test:9200/") }
    search = requests.find { |request| request.fetch("url").end_with?("/molecular_profiles_test/_search") }
    assert_equal({ "query" => { "match" => { "name" => "BRAF" } } }, JSON.parse(search.fetch("body")))
  end

  def run_initializer(environment, backend, override)
    script = <<~'RUBY'
      require "active_support/all"
      # Match Rails' Gemfile loading: MultiJson selects Oj for both clients.
      require "oj"
      require "searchkick"
      require "elasticsearch"
      require "opensearch-ruby"
      require "faraday/typhoeus"
      module Rails
        def self.env = ActiveSupport::EnvironmentInquirer.new(ARGV.fetch(0))
      end
      load "config/initializers/searchkick.rb"
      requests = []
      Typhoeus::Config.block_connection = true
      Typhoeus.stub(/\Ahttp:/) do |request|
        requests << { url: request.url, body: request.options[:body] }
        headers = { "Content-Type" => "application/json" }
        headers["X-Elastic-Product"] = "Elasticsearch" if ARGV.fetch(1) == "elasticsearch"
        body = if request.url.end_with?("/_search")
          { hits: { total: { value: 1, relation: "eq" }, hits: [{ _id: "BRAF" }] } }
        elsif ARGV.fetch(1) == "opensearch"
          { version: { number: "3.9.0", distribution: "opensearch" } }
        else
          { version: { number: "8.19.16" } }
        end
        Typhoeus::Response.new(code: 200, headers: headers, body: body.to_json)
      end
      client = Searchkick.client
      client.info
      result = client.search(index: "molecular_profiles_test", body: { query: { match: { name: "BRAF" } } })
      puts JSON.generate(client: client.class.name, queue: Searchkick.queue_name,
        hits: result.fetch("hits").fetch("hits"), requests: requests)
    RUBY
    Open3.capture3({ "SEARCH_BACKEND" => override,
      "ELASTICSEARCH_URL" => "http://elasticsearch.example.test:9200",
      "OPENSEARCH_URL" => "http://opensearch.example.test:9200" },
      RbConfig.ruby, "-rbundler/setup", "-e", script, environment, backend, chdir: Rails.root.to_s)
  end
end
