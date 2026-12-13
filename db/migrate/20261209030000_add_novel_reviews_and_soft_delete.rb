# frozen_string_literal: true

class AddNovelReviewsAndSoftDelete < ActiveRecord::Migration[8.1]
  def change
    create_table :novel_reviews do |t|
      t.references :novel, null: false, foreign_key: true
      t.references :reviewer, null: false, foreign_key: { to_table: :users }
      t.string :action, null: false
      t.text :note
      t.string :from_status, null: false
      t.string :to_status, null: false
      t.timestamps
    end

    add_index :novel_reviews, %i[novel_id created_at]
    add_column :novels, :deleted_at, :datetime
    add_index :novels, :deleted_at
  end
end
