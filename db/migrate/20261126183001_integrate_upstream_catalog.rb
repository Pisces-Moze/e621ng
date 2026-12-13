# frozen_string_literal: true

class IntegrateUpstreamCatalog < ActiveRecord::Migration[8.1]
  def change
    add_column :upstream_mirror_posts, :native_post_id, :integer
    add_foreign_key :upstream_mirror_posts, :posts, column: :native_post_id, on_delete: :nullify
    add_index :upstream_mirror_posts, :native_post_id, unique: true
    add_column :upstream_mirror_posts, :native_projected, :boolean, default: false, null: false
    add_index :upstream_mirror_posts, :id, where: "account_scope = '' AND NOT native_projected", name: :index_upstream_posts_pending_native
    add_column :upstream_mirror_posts, :upstream_data, :jsonb, default: {}, null: false
    add_column :upstream_mirror_posts, :upstream_comments, :jsonb, default: [], null: false
    add_column :upstream_mirror_posts, :comments_checked_at, :datetime
    add_column :tags, :upstream_post_count, :integer, default: 0, null: false
    add_column :upstream_mirror_tags, :native_projected, :boolean, default: false, null: false
    add_index :upstream_mirror_tags, :id, where: "NOT native_projected", name: :index_upstream_tags_pending_native
  end
end
