# frozen_string_literal: true

class AddChaptersReadToNovelEngagements < ActiveRecord::Migration[8.1]
  def change
    add_column :novel_engagements, :chapters_read, :text, array: true, default: [], null: false
  end
end
