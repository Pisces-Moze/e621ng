# frozen_string_literal: true

class CreateUpstreamMirror < ActiveRecord::Migration[8.1]
  def change
    create_table :upstream_mirror_posts do |t|
      t.bigint :upstream_id, null: false
      t.string :account_scope, null: false, default: ""
      t.string :upstream_state
      t.datetime :checked_at
      t.text :description
      t.string :rating
      t.jsonb :tag_names, default: [], null: false
      t.jsonb :artist_tags, default: [], null: false
      t.bigint :uploader_id
      t.string :uploader_name
      t.string :md5
      t.string :file_ext
      t.bigint :file_size
      t.text :original_url
      t.text :preview_url
      t.datetime :cached_at
      t.datetime :preview_cached_at
      t.datetime :media_retry_at
      t.string :media_error
      t.timestamps

      t.index %i[account_scope upstream_id], unique: true, name: :index_upstream_mirror_posts_on_scope_and_id
      t.index :tag_names, using: :gin
      t.index %i[account_scope checked_at], name: :index_upstream_mirror_posts_on_refresh
      t.index %i[account_scope checked_at], where: "cached_at IS NOT NULL"
      t.index %i[account_scope upstream_id], where: "upstream_state = 'available' AND cached_at IS NULL", name: :index_upstream_mirror_posts_pending
    end

    create_table :upstream_mirror_tags do |t|
      t.string :name, null: false
      t.integer :category, null: false
      t.jsonb :upstream_payload, null: false
      t.index %i[name category]
    end

    create_table :upstream_mirror_settings do |t|
      t.string :username
      t.text :encrypted_credentials
      t.bigint :post_cursor
      t.boolean :post_backfill_complete, null: false, default: false
      t.bigint :tag_cursor
      t.datetime :tag_cycle_completed_at
      t.datetime :last_synced_at
      t.text :last_error
      t.timestamps
    end
  end
end
