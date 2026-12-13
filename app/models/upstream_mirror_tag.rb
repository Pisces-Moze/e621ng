# frozen_string_literal: true

class UpstreamMirrorTag < ApplicationRecord
  def self.ingest(records)
    rows = records.uniq { |tag| Integer(tag.fetch("id")) }.map do |tag|
      { id: tag.fetch("id"), name: tag.fetch("name"), category: tag.fetch("category"), upstream_payload: tag, native_projected: false }
    end
    return if rows.empty?

    upsert_all(rows, unique_by: :id, on_duplicate: Arel.sql(<<~SQL.squish))
      category = EXCLUDED.category, upstream_payload = EXCLUDED.upstream_payload,
      native_projected = upstream_mirror_tags.native_projected AND upstream_mirror_tags.upstream_payload = EXCLUDED.upstream_payload
      WHERE upstream_mirror_tags.name = EXCLUDED.name
        AND (upstream_mirror_tags.upstream_payload->>'updated_at' IS NULL OR
             (EXCLUDED.upstream_payload->>'updated_at')::timestamptz >= (upstream_mirror_tags.upstream_payload->>'updated_at')::timestamptz)
    SQL
  end
end
