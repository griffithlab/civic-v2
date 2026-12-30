class UpgradeRubyLlmTo22 < ActiveRecord::Migration[8.1]
  OPERATIONS_2_1 = %w[chat embedding moderation image speech transcription ocr rerank judgment video research].freeze

  def change
    add_column :chats_chats, :claim_token, :string
    add_column :chats_chats, :claimed_until, :datetime
    add_index :chats_chats, :claimed_until, where: "claim_token IS NOT NULL"

    add_column :chats_messages, :phase, :string
    add_column :chats_messages, :continuation, :text

    add_column :ruby_llm_tool_calls, :provider_call_id, :string
    add_column :ruby_llm_tool_calls, :namespace, :string
    add_column :ruby_llm_tool_calls, :claimed_until, :datetime

    change_table :ruby_llm_usages do |t|
      t.string :workflow_id, :workflow_name, :workflow_step_id, :workflow_step_name
      t.index :workflow_id
      t.integer :characters, :search_units
      t.decimal :audio_seconds, precision: 16, scale: 6
      t.decimal :characters_cost, :audio_seconds_cost, :search_units_cost, precision: 16, scale: 10
    end

    reversible do |dir|
      dir.up { replace_usage_operations(OPERATIONS_2_1 + %w[code_execution]) }
      dir.down { replace_usage_operations(OPERATIONS_2_1) }
    end

    create_table :ruby_llm_queued_messages do |t|
      t.references :chat, polymorphic: true, null: false
      t.references :sender, polymorphic: true
      t.text :content
      t.boolean :steer, default: true, null: false
      t.timestamps
    end

    create_table :ruby_llm_chat_files do |t|
      t.references :chat, polymorphic: true, null: false, index: false
      t.references :owner, polymorphic: true
      t.string :path, null: false
      t.string :content_type
      t.bigint :byte_size
      t.string :digest
      t.text :text
      t.string :read_digest
      t.timestamps
      t.index [ :chat_type, :chat_id, :path ]
    end
  end

  private

  def replace_usage_operations(operations)
    # Rails generates different names for the original SQL and a schema.rb load.
    check = check_constraints(:ruby_llm_usages).select { |constraint| constraint.expression.match?(/\boperation\b/) }.sole
    remove_check_constraint :ruby_llm_usages, name: check.name
    add_check_constraint :ruby_llm_usages, "operation::text IN (#{operations.map { |op| connection.quote(op) }.join(", ")})"
  end
end
