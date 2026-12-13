# frozen_string_literal: true

class IndexUpstreamVersionUpdaters < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :upstream_community_entries, "kind, (payload->>'updater_id'), upstream_id DESC",
              name: "index_upstream_community_versions_on_updater",
              where: "(payload->>'updater_id') IS NOT NULL AND (payload->>'is_hidden') IS DISTINCT FROM 'true'",
              algorithm: :concurrently
  end
end
