# frozen_string_literal: true

class CreateRecommendationSignals < ActiveRecord::Migration[8.1]
  def change
    create_table :recommendation_visits do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :post, null: false, index: true, foreign_key: { on_delete: :cascade }
      t.datetime :seen_at, null: false
      t.datetime :recommended_at
      t.index %i[user_id post_id], unique: true
      t.index %i[user_id seen_at]
    end

    create_table :recommendation_searches do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :tag_name, null: false
      t.integer :hits, null: false, default: 1
      t.datetime :seen_at, null: false
      t.index %i[user_id tag_name], unique: true
      t.index %i[user_id seen_at]
    end
  end
end
