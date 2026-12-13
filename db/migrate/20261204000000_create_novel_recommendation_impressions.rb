# frozen_string_literal: true

class CreateNovelRecommendationImpressions < ActiveRecord::Migration[8.1]
  def change
    create_table :novel_recommendation_impressions do |t|
      t.references :novel, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :batch, null: false, limit: 24
      t.integer :position, null: false
      t.datetime :created_at, null: false
      t.datetime :clicked_at
      t.index %i[user_id batch position], unique: true, name: "index_novel_impressions_on_batch_position"
      t.index %i[user_id created_at], name: "index_novel_impressions_on_user_and_time"
      t.index :created_at
    end
  end
end
