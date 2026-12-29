class AddRubyLlmV114Columns < ActiveRecord::Migration[8.1]
  def up
    return unless column_exists?(:chats_tool_calls, :thought_signature, :string)

    change_column :chats_tool_calls, :thought_signature, :text
  end

  def down
    return unless column_exists?(:chats_tool_calls, :thought_signature, :text)

    change_column :chats_tool_calls, :thought_signature, :string
  end
end
