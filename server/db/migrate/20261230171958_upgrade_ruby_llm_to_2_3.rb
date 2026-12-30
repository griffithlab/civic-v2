class UpgradeRubyLlmTo23 < ActiveRecord::Migration[8.1]
  OPERATIONS_2_2 = %w[chat embedding moderation image speech transcription ocr rerank judgment video research code_execution].freeze

  def change
    add_reference :ruby_llm_tool_calls, :background_result, polymorphic: true
    add_column :ruby_llm_chat_files, :source_blob_key, :string

    reversible do |dir|
      dir.up { replace_usage_operations(OPERATIONS_2_2 + %w[composition search fetch]) }
      dir.down { replace_usage_operations(OPERATIONS_2_2) }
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
