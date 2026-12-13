# frozen_string_literal: true

class AddUpstreamMediaMonitoring < ActiveRecord::Migration[8.1]
  def change
    change_table :upstream_mirror_posts, bulk: true do |table|
      table.jsonb :media_health, null: false, default: {}
      table.datetime :media_checked_at
      table.datetime :media_check_at
      table.integer :media_check_attempts, null: false, default: 0
      table.text :media_check_error
      table.datetime :preview_retry_at
      table.integer :preview_attempts, null: false, default: 0
      table.text :preview_error
    end
    add_index :upstream_mirror_posts, [:media_check_at, :id],
              where: "archive_key = '' AND upstream_state = 'available' AND md5 IS NOT NULL",
              name: :index_upstream_posts_media_scan
    add_index :upstream_mirror_posts, :preview_retry_at, where: "preview_retry_at IS NOT NULL",
              name: :index_upstream_posts_preview_retry
  end
end
