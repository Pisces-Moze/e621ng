# frozen_string_literal: true

class P6VideoView < ApplicationRecord
  MAX_PLAY_MS = 120_000

  def self.token(user, post)
    RecommendationVisit.verifier.generate([user.id, post.id, post.md5, Time.current.to_i],
      purpose: :p6_video_play, expires_in: 2.hours)
  end

  def self.record!(user, post, token, milliseconds)
    return false unless post.is_video? && token.is_a?(String) && token.bytesize < 512
    user_id, post_id, digest, issued = RecommendationVisit.verifier.verified(token, purpose: :p6_video_play)
    return false unless [user_id, post_id, digest] == [user.id, post.id, post.md5] && issued.is_a?(Integer)

    now = Time.current
    elapsed = (now.to_i - issued + 1) * 1000
    return false unless milliseconds&.between?(1, [elapsed, MAX_PLAY_MS].min)

    upsert_all([{ user_id: user.id, post_id: post.id, watched_on: now.utc.to_date, played_ms: milliseconds, updated_at: now }],
      unique_by: %i[user_id post_id watched_on], on_duplicate: Arel.sql(<<~SQL.squish))
      played_ms = EXCLUDED.played_ms, updated_at = EXCLUDED.updated_at
      WHERE p6_video_views.played_ms < EXCLUDED.played_ms
    SQL
    true
  end

  # KuaiRand: short play < min(3s, duration); valid >= min(7s, duration);
  # long play >= min(18s, duration). Normalize short clips by their actual length.
  def self.engagement(milliseconds, duration)
    return :unknown unless duration.to_f.positive?
    length = (duration.to_f * 1000).round
    return :skip if milliseconds < [3000, length].min
    return :complete if milliseconds >= length
    return :long if milliseconds >= 18_000
    return :valid if milliseconds >= 7_000

    :brief
  end
end
