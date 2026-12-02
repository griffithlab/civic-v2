class ResetChatsForRubyLlmV2 < ActiveRecord::Migration[8.1]
  def up
    # Conversation history is intentionally discarded. Run with chat workers
    # stopped. Keep sequences, users, document text and shared storage blobs.
    execute "DELETE FROM active_storage_attachments WHERE record_type IN ('Chats::Message', 'Chats::Chat')"
    execute "UPDATE chats_messages SET tool_call_id = NULL"
    execute "DELETE FROM chats_tool_calls"
    execute "DELETE FROM chats_messages"
    execute "DELETE FROM chats_chats"
    execute "DELETE FROM chats_models"

    rename_table :chats_models, :ruby_llm_models
    add_column :ruby_llm_models, :unlisted_at, :datetime

    rename_column :chats_chats, :model_id, :ruby_llm_model_id
    add_column :chats_chats, :cancelled, :boolean, default: false, null: false
    add_column :chats_chats, :response_error, :string

    remove_reference :chats_messages, :model, foreign_key: { to_table: :ruby_llm_models }
    remove_reference :chats_messages, :tool_call, foreign_key: { to_table: :chats_tool_calls }
    remove_columns :chats_messages, :input_tokens, :output_tokens, :cached_tokens,
      :cache_creation_tokens, :thinking_tokens, :content_raw
    remove_index :chats_messages, :role
    add_column :chats_messages, :cache_until_here, :boolean, default: false, null: false
    add_column :chats_messages, :finish_reason, :string
    add_column :chats_messages, :citations, :jsonb
    add_column :chats_messages, :server_tool_calls, :jsonb
    add_column :chats_messages, :raw_content, :jsonb
    add_column :chats_messages, :raw_reasoning, :jsonb

    remove_foreign_key :chats_tool_calls, :chats_messages
    rename_table :chats_tool_calls, :ruby_llm_tool_calls
    remove_index :ruby_llm_tool_calls, :message_id
    add_column :ruby_llm_tool_calls, :message_type, :string, null: false
    add_index :ruby_llm_tool_calls, [ :message_type, :message_id ]
    add_reference :ruby_llm_tool_calls, :result, polymorphic: true
    add_column :ruby_llm_tool_calls, :approval, :string
    add_column :ruby_llm_tool_calls, :remote, :boolean, default: false, null: false

    # RubyLLM 2.0's standard internal tables, from its install generator.
    create_table :ruby_llm_usages do |t|
      t.references :chat, polymorphic: true, null: false
      t.references :message, polymorphic: true
      t.string :operation, null: false
      t.string :provider, null: false
      t.string :model, null: false
      t.string :status, null: false
      t.integer :input_tokens
      t.integer :output_tokens
      t.integer :cache_read_tokens
      t.integer :cache_write_tokens
      t.integer :thinking_tokens
      t.decimal :input_cost, precision: 16, scale: 10
      t.decimal :output_cost, precision: 16, scale: 10
      t.decimal :cache_read_cost, precision: 16, scale: 10
      t.decimal :cache_write_cost, precision: 16, scale: 10
      t.decimal :thinking_cost, precision: 16, scale: 10
      t.decimal :total_cost, precision: 16, scale: 10
      t.timestamps
      t.index :status
      t.check_constraint "operation IN ('chat', 'embedding', 'moderation', 'image', 'speech', 'transcription', 'ocr', 'rerank')"
      t.check_constraint "status IN ('pending', 'succeeded', 'failed', 'cancelled')"
    end

    create_table :ruby_llm_batches do |t|
      t.string :provider_batch_id, null: false
      t.string :provider, null: false
      t.string :status, null: false
      t.string :raw_status
      t.boolean :completed, null: false, default: false
      t.string :chat_type
      t.string :batch_protocol
      t.jsonb :chat_ids, default: []
      t.jsonb :request_counts
      t.jsonb :reported_cost
      t.timestamps
      t.index [ :provider, :provider_batch_id ], unique: true
      t.index :status
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Restore the previous database and application together"
  end
end
