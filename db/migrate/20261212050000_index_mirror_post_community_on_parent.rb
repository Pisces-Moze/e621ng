# frozen_string_literal: true

class IndexMirrorPostCommunityOnParent < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    previous = connection.select_value("SHOW statement_timeout")
    valid = connection.select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass('index_upstream_post_community_on_parent')")
    return if valid

    execute "SET statement_timeout = '9min'"
    execute "DROP INDEX CONCURRENTLY IF EXISTS index_upstream_post_community_on_parent" unless valid.nil?
    execute <<~SQL
      CREATE INDEX CONCURRENTLY index_upstream_post_community_on_parent
      ON upstream_community_entries (parent_id, kind, upstream_id)
      WHERE kind IN ('notes', 'comments')
    SQL
  ensure
    execute "SET statement_timeout = #{connection.quote(previous)}" if previous && !valid
  end

  def down
    execute "DROP INDEX CONCURRENTLY IF EXISTS index_upstream_post_community_on_parent"
  end
end
