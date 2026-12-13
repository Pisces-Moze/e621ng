# frozen_string_literal: true

class AddNovelStudioAndCommunity < ActiveRecord::Migration[8.1]
  def up
    add_column :novel_engagements, :reaction, :integer, null: false, default: 0
    add_column :novel_engagements, :reacted_at, :datetime
    add_column :novel_engagements, :favorited_at, :datetime
    add_check_constraint :novel_engagements, "reaction BETWEEN -1 AND 1", name: "novel_reaction_range"
    add_index :novel_engagements, %i[user_id favorited_at], where: "favorited_at IS NOT NULL"

    create_table :novel_comments do |t|
      t.references :novel, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.text :body, null: false
      t.timestamps
      t.index %i[novel_id id]
    end

    create_table :novel_tags do |t|
      t.string :category, null: false
      t.string :name, null: false
      t.text :description, null: false, default: ""
      t.index %i[category name], unique: true
    end

    create_table :novel_taggings do |t|
      t.references :novel, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :novel_tag, null: false, foreign_key: { on_delete: :cascade }
      t.index %i[novel_id novel_tag_id], unique: true
    end

    execute <<~SQL
      CREATE TEMP TABLE novel_tag_backfill ON COMMIT DROP AS
        SELECT novels.id AS novel_id, groups.category, labels.name
        FROM novels
        CROSS JOIN LATERAL jsonb_each(COALESCE(published_data->'tag_groups',
          jsonb_build_object('general', COALESCE(published_data->'tags', '[]'::jsonb)))) AS groups(category, tags)
        CROSS JOIN LATERAL jsonb_array_elements_text(groups.tags) AS labels(name)
        WHERE published_at IS NOT NULL;

      INSERT INTO novel_tags (category, name)
      SELECT DISTINCT category, name FROM novel_tag_backfill ON CONFLICT DO NOTHING;

      INSERT INTO novel_taggings (novel_id, novel_tag_id)
      SELECT source.novel_id, tags.id FROM novel_tag_backfill source
      JOIN novel_tags tags USING (category, name) ON CONFLICT DO NOTHING;
    SQL
  end

  def down
    drop_table :novel_taggings
    drop_table :novel_tags
    drop_table :novel_comments
    remove_index :novel_engagements, %i[user_id favorited_at]
    remove_check_constraint :novel_engagements, name: "novel_reaction_range"
    remove_columns :novel_engagements, :reaction, :reacted_at, :favorited_at
  end
end
