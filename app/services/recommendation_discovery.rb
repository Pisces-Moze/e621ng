# frozen_string_literal: true

class RecommendationDiscovery
  def self.from_favorites(user_id, seeds)
    return {} if seeds.empty?

    peers = seeds.flat_map do |post_id|
      Favorite.where(post_id: post_id).where.not(user_id: user_id).limit(20).pluck(:user_id)
    end.tally.sort_by { |id, overlap| [-overlap, id] }.first(16).map(&:first)
    return {} if peers.size < 2

    User.where(id: peers).joins(<<~SQL.squish)
      CROSS JOIN LATERAL (
        SELECT post_id FROM favorites WHERE favorites.user_id = users.id
        ORDER BY created_at DESC LIMIT 24
      ) AS recent_favorites
    SQL
        .where.not("recent_favorites.post_id" => seeds)
        .group("recent_favorites.post_id").having("COUNT(*) >= 2")
        .order(Arel.sql("COUNT(*) DESC, recent_favorites.post_id DESC")).limit(48).count.transform_keys(&:to_i)
  end
end
