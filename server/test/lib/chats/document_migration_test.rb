require "test_helper"
require_relative "../../../db/migrate/20260916215000_use_titan_document_embeddings"

class Chats::DocumentMigrationTest < ActiveSupport::TestCase
  test "embedding migration deletes both document sources and permits a fresh import" do
    connection = ActiveRecord::Base.connection
    # Shadow the real table on this connection; no existing documents are touched.
    connection.execute("CREATE TEMPORARY TABLE chats_documents (LIKE public.chats_documents INCLUDING ALL) ON COMMIT DROP")
    connection.execute("ALTER TABLE pg_temp.chats_documents ALTER COLUMN embedding TYPE vector(3072)")
    old_vector = connection.quote(([ 1.0 ] + Array.new(3071, 0.0)).to_json)
    connection.execute(<<~SQL)
      INSERT INTO pg_temp.chats_documents (id, title, content, content_hash, location, document_source, embedding)
      VALUES (1, 'Guide', 'Old documentation', 'guide', 'guide.html', 0, #{old_vector}),
             (2, 'Publication', 'Old publication', '123', '123.pdf', 1, #{old_vector})
    SQL

    migration = UseTitanDocumentEmbeddings.new
    migration.suppress_messages { migration.migrate(:up) }

    assert_equal 0, connection.select_value("SELECT COUNT(*) FROM pg_temp.chats_documents")
    embedding = connection.columns("pg_temp.chats_documents").find { |column| column.name == "embedding" }
    assert_equal "vector(1024)", embedding.sql_type

    vector = connection.quote(([ 1.0 ] + Array.new(1023, 0.0)).to_json)
    connection.execute(<<~SQL)
      INSERT INTO pg_temp.chats_documents (id, title, content, content_hash, location, document_source, embedding)
      VALUES (3, 'Guide', 'Reimported documentation', 'guide', 'guide.html', 0, #{vector}),
             (4, 'Publication', 'Reimported publication', '123', '123.pdf', 1, #{vector})
    SQL
    assert_equal [ 1024, 1024 ], connection.select_values("SELECT vector_dims(embedding) FROM pg_temp.chats_documents ORDER BY id")
    assert_raises(ActiveRecord::IrreversibleMigration) { migration.suppress_messages { migration.migrate(:down) } }
  ensure
    connection.execute("DROP TABLE IF EXISTS pg_temp.chats_documents")
  end
end
