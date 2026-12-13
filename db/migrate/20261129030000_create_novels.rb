# frozen_string_literal: true

class CreateNovels < ActiveRecord::Migration[8.1]
  def change
    create_table :novels do |t|
      t.references :author, null: false, foreign_key: { to_table: :users, on_delete: :cascade }
      t.references :reviewer, foreign_key: { to_table: :users, on_delete: :nullify }
      t.jsonb :draft, null: false, default: {}
      t.jsonb :published_data
      t.bigint :draft_cover_id
      t.bigint :published_cover_id
      t.string :review_status, null: false, default: "draft"
      t.text :review_note
      t.datetime :submitted_at
      t.datetime :published_at
      t.integer :lock_version, null: false, default: 0
      t.timestamps
      t.index %i[review_status submitted_at]
      t.index :published_at, where: "published_at IS NOT NULL"
    end

    create_table :novel_covers do |t|
      t.references :novel, null: false, foreign_key: { on_delete: :cascade }
      t.string :content_type, null: false
      t.binary :data, null: false
      t.timestamps
    end

    create_table :novel_engagements do |t|
      t.references :novel, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :read_at
      t.datetime :recommended_at
      t.datetime :rated_at
      t.integer :rating
      t.index %i[novel_id user_id], unique: true
      t.check_constraint "rating IS NULL OR rating BETWEEN 1 AND 5", name: "novel_engagement_rating_range"
    end
  end
end
