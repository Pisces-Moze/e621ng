# frozen_string_literal: true
class AddUpstreamProfileAndCommentBaselines < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!
  def up
    previous_timeout = connection.select_value("SHOW statement_timeout")
    execute "SET statement_timeout = '120s'"
    add_column :users, :upstream_profile, :jsonb, default: {}, null: false unless column_exists?(:users, :upstream_profile)
    add_column :users, :upstream_profile_checked_at, :datetime unless column_exists?(:users, :upstream_profile_checked_at)
    add_column :comments, :upstream_score, :integer, default: 0, null: false unless column_exists?(:comments, :upstream_score)
    # Preserve local votes while deriving the imported baseline of existing rows.
    cursor = 0
    loop do
      ids = select_values("SELECT id FROM comments WHERE upstream_id IS NOT NULL AND id > #{cursor} ORDER BY id LIMIT 2000").map(&:to_i)
      break if ids.empty?
      execute <<~SQL
        UPDATE comments SET upstream_score = score - COALESCE(
          (SELECT sum(score) FROM comment_votes WHERE comment_id = comments.id), 0)
        WHERE id = ANY(ARRAY[#{ids.join(",")}])
      SQL
      cursor = ids.last
    end
    add_index :comments, [:upstream_id, :post_id], unique: true, name: "index_comments_on_upstream_identity",
      algorithm: :concurrently, if_not_exists: true
    remove_index :comments, name: "index_comments_on_upstream_id", algorithm: :concurrently, if_exists: true
  ensure
    execute "SET statement_timeout = #{connection.quote(previous_timeout)}" if previous_timeout
  end
  def down
    raise ActiveRecord::IrreversibleMigration, "Comment identities preserve archived media versions."
  end
end
