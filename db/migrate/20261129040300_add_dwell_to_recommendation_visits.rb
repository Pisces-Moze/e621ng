# frozen_string_literal: true

class AddDwellToRecommendationVisits < ActiveRecord::Migration[8.1]
  def change
    change_table :recommendation_visits, bulk: true do |t|
      t.date :dwell_on
      t.integer :dwell_ms
    end
  end
end
