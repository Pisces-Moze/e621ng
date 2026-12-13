# frozen_string_literal: true

class IndexMirrorRetryLookups < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEXES = {
    index_upstream_blips_on_parent: <<~SQL,
      ON upstream_community_entries (parent_id, upstream_id) WHERE kind = 'blips'
    SQL
    index_upstream_original_retry_catalog: <<~SQL,
      ON upstream_mirror_posts (media_retry_at) WHERE media_retry_at IS NOT NULL
        AND archive_key = '' AND upstream_state = 'available'
    SQL
    index_upstream_removal_review_candidates: <<~SQL,
      ON upstream_mirror_posts ((cached_at IS NOT NULL) DESC, upstream_id DESC)
        WHERE account_scope = '' AND archive_key = '' AND upstream_state = 'deleted' AND md5 IS NOT NULL
          AND (native_post_id IS NOT NULL OR cached_at IS NOT NULL)
    SQL
  }.freeze

  def up
    previous = connection.select_value("SHOW statement_timeout")
    execute "SET statement_timeout = '9min'"
    INDEXES.each do |name, definition|
      valid = connection.select_value("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass(#{connection.quote(name.to_s)})")
      next if valid

      execute "DROP INDEX CONCURRENTLY IF EXISTS #{name}" unless valid.nil?
      execute "CREATE INDEX CONCURRENTLY #{name} #{definition}"
    end
  ensure
    execute "SET statement_timeout = #{connection.quote(previous)}" if previous
  end

  def down
    INDEXES.each_key { |name| execute "DROP INDEX CONCURRENTLY IF EXISTS #{name}" }
  end
end
