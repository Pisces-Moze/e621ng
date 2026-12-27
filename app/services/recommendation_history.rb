# frozen_string_literal: true

# Ruby adaptation of xai-org/x-algorithm's PreviouslyServedPostsFilter.
# Only record returned cards, never a whole prefetched ranking. No feedback
# signal is inferred from delivery. See LICENSE.x-algorithm.
class RecommendationHistory
  LIMIT = 1_200
  TTL = 48.hours.to_i

  def initialize(user)
    @key = ["rec-served-v1", Rails.env, CurrentSite.id, user.id, user.created_at.to_f, CurrentUser.safe_mode?].join(":")
  end

  def recent
    Cache.redis.zrevrangebyscore(@key, "+inf", Time.current.to_i - TTL).map(&:to_i)
  rescue Redis::BaseError
    []
  end

  def record(posts)
    ids = posts.flat_map { |post| [post.id, post.parent_id] }.compact.uniq
    return if ids.empty?

    now = Time.current.to_f
    Cache.redis.multi do |redis|
      redis.zadd(@key, ids.map { |id| [now, id.to_s] })
      redis.zremrangebyrank(@key, 0, -LIMIT - 1)
      redis.expire(@key, TTL)
    end
  rescue Redis::BaseError
    nil
  end
end
