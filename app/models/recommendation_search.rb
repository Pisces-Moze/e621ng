# frozen_string_literal: true

class RecommendationSearch < ApplicationRecord
  def self.record!(user, query)
    included, excluded = TagQuery.scan(query).partition { |term| !term.start_with?("-") }
    included = canonical_tags(included, "~")
    excluded = canonical_tags(excluded, "-")
    positive = included - excluded
    negative = excluded - included
    return if positive.empty? && negative.empty?

    now = Time.current
    rows = Tag.where(name: positive | negative).order(:name).pluck(:name).map do |name|
      ignored = negative.include?(name)
      { user_id: user.id, tag_name: name, seen_at: now, hits: ignored ? 0 : 1,
        excluded_hits: ignored ? 1 : 0, excluded_at: (now if ignored) }
    end
    upsert_all(rows, unique_by: %i[user_id tag_name], on_duplicate: Arel.sql(<<~SQL.squish)) if rows.any?
      hits = LEAST(recommendation_searches.hits + EXCLUDED.hits, 30),
      seen_at = CASE WHEN EXCLUDED.hits > 0 THEN EXCLUDED.seen_at ELSE recommendation_searches.seen_at END,
      excluded_hits = LEAST(recommendation_searches.excluded_hits + EXCLUDED.excluded_hits, 30),
      excluded_at = COALESCE(EXCLUDED.excluded_at, recommendation_searches.excluded_at)
      WHERE (EXCLUDED.hits > 0 AND (recommendation_searches.hits = 0 OR
              recommendation_searches.seen_at <= EXCLUDED.seen_at - interval '1 hour'))
         OR (EXCLUDED.excluded_hits > 0 AND (recommendation_searches.excluded_at IS NULL OR
              recommendation_searches.excluded_at <= EXCLUDED.excluded_at - interval '5 minutes'))
    SQL
  end

  def self.canonical_tags(terms, prefix)
    names = terms.map { |term| term.delete_prefix(prefix).downcase }
                 .select { |name| RecommendationProfile.literal_tag?(name) }.uniq.first(12)
    names.empty? ? [] : TagAlias.to_aliased(names).uniq
  end
  private_class_method :canonical_tags
end
