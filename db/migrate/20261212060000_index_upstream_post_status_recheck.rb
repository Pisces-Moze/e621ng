# frozen_string_literal: true

class IndexUpstreamPostStatusRecheck < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    previous = connection.select_value("SHOW statement_timeout")
    valid = connection.select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass('index_upstream_post_status_recheck')")
    return if valid

    execute "SET statement_timeout = '9min'"
    execute "DROP INDEX CONCURRENTLY IF EXISTS index_upstream_post_status_recheck" unless valid.nil?
    execute <<~SQL
      CREATE INDEX CONCURRENTLY index_upstream_post_status_recheck
      ON upstream_mirror_posts (checked_at ASC NULLS FIRST, id)
      WHERE archive_key = '' AND upstream_state IN ('unavailable', 'deleted') AND (native_post_id IS NOT NULL OR cached_at IS NOT NULL)
    SQL
  ensure
    execute "SET statement_timeout = #{connection.quote(previous)}" if previous && !valid
  end

  def down
    execute "DROP INDEX CONCURRENTLY IF EXISTS index_upstream_post_status_recheck"
  end
end
