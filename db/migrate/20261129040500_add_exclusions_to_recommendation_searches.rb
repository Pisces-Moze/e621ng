# frozen_string_literal: true

class AddExclusionsToRecommendationSearches < ActiveRecord::Migration[8.1]
  def change
    change_table :recommendation_searches, bulk: true do |t|
      t.integer :excluded_hits, default: 0, null: false
      t.datetime :excluded_at
    end
  end
end
