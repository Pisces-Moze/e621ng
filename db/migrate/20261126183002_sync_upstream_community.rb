# frozen_string_literal: true

class SyncUpstreamCommunity < ActiveRecord::Migration[8.1]
  def change
    %i[users comments forum_topics forum_posts blips].each do |table|
      add_column table, :upstream_id, :bigint
      add_index table, :upstream_id, unique: true
    end
    add_column :users, :upstream_name, :string
    add_index :users, :upstream_name
    add_column :upstream_mirror_settings, :sync_controls, :jsonb, null: false, default: {}
    add_column :upstream_mirror_settings, :sync_progress, :jsonb, null: false, default: {}

    create_table :upstream_community_entries do |t|
      t.string :kind, null: false
      t.bigint :upstream_id, null: false
      t.bigint :parent_id
      t.jsonb :payload, null: false
      t.boolean :projected, default: false, null: false
      t.index %i[kind upstream_id], unique: true
      t.index %i[kind upstream_id], where: "NOT projected", name: :index_upstream_community_pending
    end
  end
end
