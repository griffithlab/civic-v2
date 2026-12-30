class AddDeletedToChatsChats < ActiveRecord::Migration[8.1]
  def change
    add_column :chats_chats, :deleted, :boolean, default: false, null: false
    add_index :chats_chats, [ :user_id, :created_at ],
      where: "deleted = false",
      name: "index_active_chats_on_user_and_created_at"
  end
end
