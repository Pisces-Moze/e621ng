# frozen_string_literal: true

# Adapted from xai-org/x-algorithm Home Mixer (Apache-2.0, LICENSE.x-algorithm).
# aaa167b: WeightedScorer, AuthorDiversityScorer. 303c941: PreviouslySeenPostsFilter
# and PreviouslyServedPostsFilter. Local evidence replaces Phoenix predictions.
class RecommendationMixer
  WEIGHTS = { creator: 1.8, topics: 1.0, joint: 1.5, coverage: 2.0, rating: 0.35,
              quality: 0.16, freshness: 0.65, affinity: 1.0, peers: 0.55, seen: -2.8 }.freeze

  def self.weighted_score(**signals)
    signals.sum { |name, value| WEIGHTS.fetch(name) * value.to_f }
  end

  def initialize(viewed:, served:, dominant:, artists:, refresh:, secondary: [])
    cutoff = 14.days.ago
    @seen = viewed.filter_map { |id, at| id if at && at >= cutoff }.to_set
    @served = served.to_set
    @dominant = dominant
    @secondary = secondary
    @artists = artists
    @refresh = refresh
  end

  def mix(posts, scores)
    # Group related works and duplicates before ranking. Only fall back to
    # older results for a very small pool; never force a repeat to fill a page.
    fresh, stale = posts.partition do |p|
      [p.id, p.parent_id].compact.none? { |id| @seen.include?(id) || @served.include?(id) }
    end
    pool = fresh.presence || stale.reject { |p| @served.include?(p.id) }.presence || stale
    return [] if pool.empty?

    counts = Hash.new(0)
    weights = {}
    ordered = pool.sort_by { |p| [-scores.fetch(p.id), -p.id] }
    ordered.each do |post|
      creators = post.tag_array.select { |name| @artists.include?(name) }
      position = creators.map { |name| counts[name] }.max || 0
      creators.each { |name| counts[name] += 1 }
      # Exponential decay with a floor, applied to positive scores only.
      multiplier = (1.0 - 0.38) * (0.56**position) + 0.38
      score = scores.fetch(post.id)
      weights[post.id] = [score, 0].min + [score, 0].max * multiplier
      weights[post.id] += rand * 1.2 if @refresh
    end
    ordered.sort_by! { |p| [-weights.fetch(p.id), -p.id] }
    ordered.uniq! { |p| p.md5.presence || p.id }
    ordered.uniq! { |p| p.parent_id || p.id }
    return ordered unless @dominant

    # Up to two dominant-topic slots per five cards while alternatives last.
    matches = ordered.to_h { |post| [post.id, @secondary & post.tag_array] }
    primary, other = ordered.partition { |p| p.tag_array.include?(@dominant) }
    recent = []
    frequency = Hash.new(0)
    Array.new(ordered.length) do |index|
      slot = [0, 3].include?(index % 5)
      queue = if primary.empty? || (!other.empty? && (!slot || weights[other.first.id] > weights[primary.first.id]))
        other
      else
        primary
      end
      # A ubiquitous second or third preference must not simply replace the
      # first. Prefer other interests when one dominates the last ten cards.
      over = frequency.select { |_, count| count >= 5 }.keys
      chosen = if over.empty?
        queue.shift
      else
        choice = queue.first(64).each_with_index.max_by do |post, _|
          weights[post.id] - 1.8 * (matches[post.id] & over).size
        end
        queue.delete_at(choice.last)
      end
      recent << matches[chosen.id]
      recent.last.each { |tag| frequency[tag] += 1 }
      recent.shift.each { |tag| frequency[tag] -= 1 } if recent.size > 10
      chosen
    end
  end
end
