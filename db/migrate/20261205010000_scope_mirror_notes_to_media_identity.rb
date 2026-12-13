# frozen_string_literal: true
class ScopeMirrorNotesToMediaIdentity < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!
  def up
    previous_timeout = connection.select_value("SHOW statement_timeout")
    execute "SET statement_timeout = '120s'"
    valid = connection.select_value(<<~SQL)
      SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass('index_notes_on_upstream_identity')
    SQL
    remove_index :notes, name: "index_notes_on_upstream_identity", algorithm: :concurrently if valid == false
    add_index :notes, [:upstream_id, :post_id], unique: true,
      name: "index_notes_on_upstream_identity", algorithm: :concurrently, if_not_exists: true
    remove_index :notes, name: "index_notes_on_upstream_id", algorithm: :concurrently, if_exists: true
  ensure
    execute "SET statement_timeout = #{connection.quote(previous_timeout)}" if previous_timeout
  end
  def down
    raise ActiveRecord::IrreversibleMigration, "Archived media versions may share an upstream note ID."
  end
end
