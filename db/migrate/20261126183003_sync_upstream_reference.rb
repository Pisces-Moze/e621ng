# frozen_string_literal: true

class SyncUpstreamReference < ActiveRecord::Migration[8.1]
  def change
    %i[wiki_pages help_pages artists pools notes tag_aliases tag_implications].each do |table|
      add_column table, :upstream_id, :bigint
      add_index table, :upstream_id, unique: true
    end
  end
end
