require "mcp/client"

module Chats
  class McpClient
    def self.open(transport: nil)
      settings = Rails.application.config_for(:mcps).fetch(:mcp_servers).fetch(:civic)
      transport ||= MCP::Client::HTTP.new(url: settings.fetch(:url), max_reconnection_wait: 5) do |connection|
        connection.options.open_timeout = 5
        connection.options.timeout = 30
      end
      client = MCP::Client.new(transport: transport)
      begin
        client.connect(mode: :legacy, client_info: { name: "civic", version: "2.0" })
        yield client.tools.map { |tool| McpTool.new(client, tool) }
      ensure
        begin
          transport.close
        rescue Faraday::Error => error
          # Cleanup must not hide an already persisted response or job failure.
          Rails.logger.warn("MCP session cleanup failed: #{error.class.name}")
        end
      end
    end
  end
end
