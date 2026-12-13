# frozen_string_literal: true

class AddUpstreamTagNumbers < ActiveRecord::Migration[8.1]
  def change
    add_column :tags, :upstream_id, :bigint
    add_index :tags, :upstream_id, unique: true
  end
end
