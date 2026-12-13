# frozen_string_literal: true
class IndexMissingMirrorMetadata < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    previous_timeout = connection.select_value("SHOW statement_timeout")
    execute "SET statement_timeout = '120s'"
    invalid = connection.select_value(<<~SQL)
      SELECT 1 FROM pg_index WHERE indexrelid = to_regclass('index_upstream_posts_missing_creation_time') AND NOT indisvalid
    SQL
    remove_index :upstream_mirror_posts, name: "index_upstream_posts_missing_creation_time", algorithm: :concurrently if invalid
    add_index :upstream_mirror_posts, :id, name: "index_upstream_posts_missing_creation_time",
      where: "account_scope = '' AND archive_key = '' AND upstream_state = 'available' AND (upstream_data ->> 'created_at') IS NULL",
      algorithm: :concurrently, if_not_exists: true
  ensure
    execute "SET statement_timeout = #{connection.quote(previous_timeout)}" if previous_timeout
  end

  def down
    remove_index :upstream_mirror_posts, name: "index_upstream_posts_missing_creation_time", algorithm: :concurrently, if_exists: true
  end
end
