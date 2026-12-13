# frozen_string_literal: true

class ClassifyNovelContent < ActiveRecord::Migration[8.1]
  def up
    add_column :novels, :published_rating, :string
    execute "UPDATE novels SET published_rating = 'q' WHERE published_at IS NOT NULL"
    add_check_constraint :novels, "published_rating IN ('s', 'q', 'e') AND published_rating IS NOT NULL OR " +                                 "published_rating IS NULL AND published_at IS NULL", name: "novel_published_rating"
    add_index :novels, %i[published_rating published_at], where: "published_at IS NOT NULL"
  end

  def down
    remove_check_constraint :novels, name: "novel_published_rating"
    remove_column :novels, :published_rating
  end
end
