class AddChatRateLimitExemptionToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :chat_rate_limit_exempt, :boolean, null: false, default: false
    add_index :chats_messages, [ :chat_id, :role, :created_at ]
  end
end
