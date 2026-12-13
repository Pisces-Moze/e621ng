# frozen_string_literal: true

class IndexCachedMirrorCommentsDue < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    previous = connection.select_value("SHOW statement_timeout")
    valid = connection.select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass('index_upstream_cached_comments_due')")
    return if valid

    execute "SET statement_timeout = '9min'"
    execute "DROP INDEX CONCURRENTLY IF EXISTS index_upstream_cached_comments_due" unless valid.nil?
    execute <<~SQL
      CREATE INDEX CONCURRENTLY index_upstream_cached_comments_due
      ON upstream_mirror_posts (comments_checked_at ASC NULLS FIRST, id)
      WHERE account_scope = '' AND archive_key = '' AND upstream_state = 'available' AND cached_at IS NOT NULL
    SQL
  ensure
    execute "SET statement_timeout = #{connection.quote(previous)}" if previous && !valid
  end

  def down
    execute "DROP INDEX CONCURRENTLY IF EXISTS index_upstream_cached_comments_due"
  end
end
