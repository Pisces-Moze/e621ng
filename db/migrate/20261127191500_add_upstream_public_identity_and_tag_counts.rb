# frozen_string_literal: true

class AddUpstreamPublicIdentityAndTagCounts < ActiveRecord::Migration[8.1]
  def change
    add_column :upstream_mirror_posts, :archive_key, :string, null: false, default: ""
    add_index :upstream_mirror_posts, %i[account_scope upstream_id archive_key],
              unique: true, name: :index_upstream_mirror_posts_on_public_identity
    remove_index :upstream_mirror_posts, %i[account_scope upstream_id],
                 unique: true, name: :index_upstream_mirror_posts_on_scope_and_id

    add_column :tags, :mirrored_post_count, :integer, null: false, default: 0
    add_column :upstream_mirror_posts, :native_counted_tags, :text, array: true
    add_index :upstream_mirror_posts, :id,
              where: "native_post_id IS NOT NULL AND native_counted_tags IS NULL",
              name: :index_upstream_posts_pending_tag_counts
    add_column :upstream_mirror_posts, :media_attempts, :integer, null: false, default: 0
    add_index :upstream_mirror_posts, :media_retry_at,
              where: "media_retry_at IS NOT NULL AND cached_at IS NULL",
              name: :index_upstream_posts_due_media_retry
  end
end
