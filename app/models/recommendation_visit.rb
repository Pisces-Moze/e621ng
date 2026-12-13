# frozen_string_literal: true

class RecommendationVisit < ApplicationRecord
  MAX_DWELL_MS = 120_000
  DWELL_TOKEN_TTL = 30.minutes

  def self.dwell_token(user, post)
    verifier.generate([user.id, post.id, Time.current.to_i], purpose: :post_dwell, expires_in: DWELL_TOKEN_TTL)
  end

  def self.record_dwell(user, token, milliseconds)
    return false unless token.is_a?(String) && token.bytesize < 512

    user_id, post_id, issued_at = verifier.verified(token, purpose: :post_dwell)
    return false unless user_id == user.id && issued_at.is_a?(Integer)

    now = Time.current
    elapsed_ms = (now.to_i - issued_at + 1) * 1000
    return false unless milliseconds && milliseconds.between?(250, [elapsed_ms, MAX_DWELL_MS].min)

    # Multiple visits or retries in a day keep the strongest measured view.
    day = Time.at(issued_at).utc.to_date
    where(user_id: user_id, post_id: post_id)
      .where("dwell_on IS NULL OR dwell_on < :day OR (dwell_on = :day AND dwell_ms < :duration)", day: day, duration: milliseconds)
      .update_all(dwell_on: day, dwell_ms: milliseconds)
    true
  end

  def self.record!(user, post, token)
    now = Time.current
    recommended = token.is_a?(String) && token.bytesize < 512 &&
                  verifier.verified(token, purpose: :recommendation) == [user.id, post.id]
    upsert_all([{ user_id: user.id, post_id: post.id, seen_at: now, recommended_at: (now if recommended) }],
               unique_by: %i[user_id post_id], on_duplicate: Arel.sql(<<~SQL.squish))
      seen_at = GREATEST(recommendation_visits.seen_at, EXCLUDED.seen_at),
      recommended_at = CASE
        WHEN EXCLUDED.recommended_at IS NOT NULL AND
             (recommendation_visits.recommended_at IS NULL OR recommendation_visits.recommended_at < EXCLUDED.recommended_at - interval '14 days')
        THEN EXCLUDED.recommended_at ELSE recommendation_visits.recommended_at END
      WHERE (EXCLUDED.recommended_at IS NOT NULL AND
             (recommendation_visits.recommended_at IS NULL OR recommendation_visits.recommended_at < EXCLUDED.recommended_at - interval '14 days'))
         OR recommendation_visits.seen_at < EXCLUDED.seen_at - interval '1 hour'
    SQL
  end

  def self.token(user, post)
    verifier.generate([user.id, post.id], purpose: :recommendation, expires_in: 1.day)
  end

  def self.verifier
    Rails.application.message_verifier("post_recommendation")
  end
end
