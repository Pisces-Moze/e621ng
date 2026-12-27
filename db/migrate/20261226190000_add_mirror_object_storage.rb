# frozen_string_literal: true

class AddMirrorObjectStorage < ActiveRecord::Migration[8.1]
  def change
    add_column :upstream_mirror_settings, :object_store, :jsonb, null: false, default: {}
    add_column :upstream_mirror_settings, :object_usage, :jsonb, null: false, default: {}
    add_column :upstream_mirror_settings, :database_maintenance, :boolean, null: false, default: true
    create_table :upstream_mirror_objects, id: :string, primary_key: :object_key do |t|
      t.bigint :bytes, null: false
      t.string :etag, null: false
    end
  end
end
