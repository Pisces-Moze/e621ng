# frozen_string_literal: true

class AddChangeCursorToUpstreamMirrorSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :upstream_mirror_settings, :post_change_cursor, :bigint
    add_column :upstream_mirror_settings, :idle_after_minutes, :integer, default: 5, null: false
    add_column :upstream_mirror_settings, :idle_interval_minutes, :integer, default: 1, null: false
    add_column :upstream_mirror_settings, :idle_batch, :integer
    add_column :upstream_mirror_settings, :idle_concurrency, :integer, default: 1, null: false
    add_column :upstream_mirror_settings, :idle_window_start, :string
    add_column :upstream_mirror_settings, :idle_window_end, :string
    add_column :upstream_mirror_settings, :last_idle_cache_at, :datetime
  end
end
