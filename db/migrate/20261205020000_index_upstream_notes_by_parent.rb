# frozen_string_literal: true
class IndexUpstreamNotesByParent < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!
  def change
    previous_timeout = connection.select_value("SHOW statement_timeout")
    execute "SET statement_timeout = '120s'"
    add_index :upstream_community_entries, [:parent_id, :upstream_id], where: "kind = 'notes'",
      name: "index_upstream_notes_on_parent", algorithm: :concurrently, if_not_exists: true
  ensure
    execute "SET statement_timeout = #{connection.quote(previous_timeout)}" if previous_timeout
  end
end
