# frozen_string_literal: true

class UpstreamCommunityEntry < ApplicationRecord
  VERSION_ARCHIVES = { "post_versions" => "作品编辑历史", "wiki_page_versions" => "百科编辑历史" }.freeze
  VERSION_UPDATER = "(upstream_community_entries.payload->>'updater_id')"

  def self.version_archive(kind)
    where(kind: VERSION_ARCHIVES.key?(kind) ? kind : nil)
      .where("upstream_community_entries.payload->>'is_hidden' IS DISTINCT FROM 'true'")
      .where("#{VERSION_UPDATER} IS NOT NULL")
  end

  def self.ingest(kind, rows)
    parent_key = { "comments" => "post_id", "notes" => "post_id", "forum_posts" => "topic_id", "blips" => "response_to" }[kind]
    entries = rows.uniq { |row| row.fetch("id") }.sort_by { |row| row.fetch("id").to_i }.map do |row|
      { kind: kind, upstream_id: row.fetch("id"), parent_id: row[parent_key], payload: row }
    end
    return if entries.empty?

    upsert_all(entries, unique_by: %i[kind upstream_id], on_duplicate: Arel.sql(<<~SQL.squish))
      payload = EXCLUDED.payload, parent_id = EXCLUDED.parent_id,
      projected = upstream_community_entries.projected AND upstream_community_entries.payload = EXCLUDED.payload
      WHERE (upstream_community_entries.parent_id IS NULL OR upstream_community_entries.parent_id = EXCLUDED.parent_id)
        AND (upstream_community_entries.payload->>'created_at' IS NULL OR EXCLUDED.payload->>'created_at' IS NULL
             OR (upstream_community_entries.payload->>'created_at')::timestamptz = (EXCLUDED.payload->>'created_at')::timestamptz)
        AND (upstream_community_entries.payload->>'updated_at' IS NULL OR
             (EXCLUDED.payload->>'updated_at')::timestamptz >= (upstream_community_entries.payload->>'updated_at')::timestamptz)
        AND (EXCLUDED.kind NOT IN ('tag_aliases', 'tag_implications') OR
             (upstream_community_entries.payload->>'antecedent_name' = EXCLUDED.payload->>'antecedent_name'
              AND upstream_community_entries.payload->>'consequent_name' = EXCLUDED.payload->>'consequent_name'))
    SQL
  end
end
