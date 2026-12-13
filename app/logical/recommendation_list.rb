# frozen_string_literal: true

# 推荐页的“冻结列表”。
# 推荐顺序是每次请求现算的个性化排序，无法用标签查询复现；
# 因此把当次结果按顺序存进 Redis，用不透明 token 引用。
# 作品页据此就能按同一次推荐的顺序“下一张”，不必改作品编号，也不必改 URL 里的编号。
class RecommendationList
  KEY_PREFIX = "recommendation_list:"
  TTL = 1.hour
  TOKEN_PATTERN = /\A[A-Za-z0-9_-]{16,64}\z/

  class << self
    def store(ids)
      token = SecureRandom.urlsafe_base64(18)
      Cache.redis.setex(key(token), TTL.to_i, ids.map(&:to_i).to_json)
      token
    end

    def ids(token)
      return [] unless token.is_a?(String) && TOKEN_PATTERN.match?(token)

      raw = Cache.redis.get(key(token))
      return [] if raw.blank?

      parsed = JSON.parse(raw)
      parsed.is_a?(Array) ? parsed.map(&:to_i) : []
    rescue JSON::ParserError
      []
    end

    private

    def key(token)
      "#{KEY_PREFIX}#{token}"
    end
  end
end
