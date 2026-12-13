# frozen_string_literal: true

class AddCacheMountsToUpstreamMirrorSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :upstream_mirror_settings, :cache_mounts, :jsonb, default: [], null: false
  end
end
