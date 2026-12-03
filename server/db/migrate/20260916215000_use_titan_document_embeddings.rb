class UseTitanDocumentEmbeddings < ActiveRecord::Migration[8.1]
  def up
    # Reimport documentation and publications from the original files after
    # migration, using Titan on AWS and OpenAI in development.
    execute "DELETE FROM chats_documents"
    remove_column :chats_documents, :embedding
    add_column :chats_documents, :embedding, :vector, limit: 1024
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Documents must be reimported from the original files or restored from backup"
  end
end
