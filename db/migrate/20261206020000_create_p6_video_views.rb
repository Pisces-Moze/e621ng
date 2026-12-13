# frozen_string_literal: true

class CreateP6VideoViews < ActiveRecord::Migration[8.1]
  def change
    create_table :p6_video_views do |t|
      t.bigint :user_id, null: false
      t.bigint :post_id, null: false
      t.date :watched_on, null: false
      t.integer :played_ms, null: false
      t.datetime :updated_at, null: false
      t.index %i[user_id post_id watched_on], unique: true
      t.index %i[user_id updated_at]
    end
  end
end
