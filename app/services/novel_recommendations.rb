# frozen_string_literal: true

class NovelRecommendations
  PROFILE_TTL = 2.minutes
  DIVERSITY_WINDOW = 8
  DIVERSITY_PENALTY = 0.75

  attr_reader :stats

  def initialize(user)
    @user = user
    @now = Time.current
  end

  def self.related(book)
    scope = Novel.readable.where(published_rating: book.published_rating).where.not(id: book.id)
    ranked_ids = NovelTagging.where(novel_id: scope.select(:id), novel_tag_id: book.novel_taggings.select(:novel_tag_id))
                            .group(:novel_id).order(Arel.sql("COUNT(*) DESC, novel_id DESC")).limit(6).pluck(:novel_id)
    ranked = scope.summaries.includes(:author).where(id: ranked_ids).index_by(&:id).values_at(*ranked_ids)
    ranked + scope.summaries.includes(:author).where.not(id: ranked_ids).order(published_at: :desc, id: :desc).limit(6 - ranked.size).to_a
  end

  def weights
    @weights ||= Rails.cache.fetch(self.class.profile_key(@user.id, Novel.available_ratings.keys), expires_in: PROFILE_TTL) do
      build_weights
    end
  end

  def self.profile_key(user_id, ratings)
    ["novel-preferences-v2", user_id, ratings]
  end

  def self.invalidate_profile(user_id)
    [["s"], Novel::CONTENT_RATINGS.keys].each { |ratings| Rails.cache.delete(profile_key(user_id, ratings)) }
  end

  def eligible(scope)
    excluded = NovelEngagement.where(user_id: @user.id)
                              .where("read_at IS NOT NULL OR cardinality(chapters_read) > 0 OR reaction = -1 OR rating IN (1, 2)")
    scope.where.not(author_id: @user.id).where.not(id: excluded.select(:novel_id))
  end

  def results(scope: Novel.readable, limit: 30, seed: nil)
    scope = eligible(scope).summaries.includes(:author)
    profile = weights
    topics = profile.fetch(:topics).max_by(64) { |_, weight| weight.abs }.to_h
    authors = profile.fetch(:authors)
    tag_counts = tag_frequencies(topics)
    favorite_tags = topics.select { |_, weight| weight.positive? }.max_by(16) do |key, weight|
      weight / tag_frequency_factor(tag_counts, key)
    end.map(&:first)
    favorite_authors = authors.select { |_, weight| weight.positive? }.max_by(8) { |_, weight| weight }.map(&:first)
    matches = scope.where(author_id: favorite_authors)
    if favorite_tags.any?
      liked_tags = NovelTag.where([:category, :name] => favorite_tags)
      matches = matches.or(scope.where(id: NovelTagging.where(novel_tag: liked_tags).select(:novel_id)))
    end
    newest = { published_at: :desc, id: :desc }
    popular = popular_ids
    books = (matches.order(newest).limit(96).to_a + scope.order(newest).limit(72).to_a +
      scope.where(id: popular).in_order_of(:id, popular).limit(72).to_a).uniq(&:id)
    counts = NovelEngagement.recommendation_stats(books.map(&:id))
    @stats = counts.transform_values { |reads, votes, average, _favorites| [reads, votes, average&.round(1)] }
    random = Random.new(seed ? seed.to_i(16) : Random.new_seed)
    candidates = books.sort_by(&:id).map do |book|
      tags = book.tag_groups.flat_map { |category, names| names.map { |name| [category, name] } }.to_set
      author = Math.asinh(authors.fetch(book.author_id, 0.0) / 2.0).clamp(-2.5, 2.5)
      topic = tags.sum do |key|
        Math.asinh(topics.fetch(key, 0.0)) / tag_frequency_factor(tag_counts, key)
      end / Math.sqrt([tags.size, 1].max)
      joint = [author, topic].min.clamp(0, 2.5)
      reads, votes, average, favorites = counts.fetch(book.id, [0, 0, nil, 0])
      quality = ((average.to_f * votes + 3.0 * 5) / (votes + 5) - 3) * 0.45
      popularity = Math.log(1 + reads) * 0.12 + Math.log(1 + favorites) * 0.32 + quality
      recency = 0.2 * decay(book.published_at, 60.days)
      score = 1.6 * author + topic + joint + popularity + recency + random.rand * 0.3
      [book, tags, tags.select { |category, _| category == "copyright" }.to_set, score]
    end
    diversify(candidates, limit, random)
  end

  private

  def build_weights
    topics = Hash.new(0.0)
    authors = Hash.new(0.0)
    Novel.readable.summaries.where(id: history.keys).where.not(author_id: @user.id).each do |book|
      entry = history.fetch(book.id)
      chapters = entry.chapters_read.size
      weight = if chapters.positive?
                 (0.5 + 1.2 * Math.log(chapters)).clamp(0.0, 4.0)
               else
                 entry.read_at ? 0.5 : 0.0
               end
      weight *= decay(entry.read_at, 60.days)
      weight += weighted_feedback((entry.rating - 3) * 2.5, entry.rated_at, entry.recommended_at) if entry.rating
      weight += weighted_feedback(5, entry.reacted_at, entry.recommended_at) if entry.reaction == 1
      weight -= 7 * decay(entry.reacted_at, 180.days) if entry.reaction == -1
      weight += weighted_feedback(8, entry.favorited_at, entry.recommended_at) if entry.favorited_at
      authors[book.author_id] = weight if weight.abs > authors[book.author_id].abs
      tag_count = book.tag_groups.values.sum(&:size)
      share = weight / Math.sqrt([tag_count, 1].max)
      book.tag_groups.each do |category, names|
        names.each { |name| topics[[category, name]] += share }
      end
    end
    { topics: topics, authors: authors }
  end

  def tag_frequencies(topics)
    keys = topics.keys.sort
    return {} if keys.empty?

    Rails.cache.fetch(["novel-tag-frequency-v1", Digest::SHA256.hexdigest(keys.to_json)], expires_in: 15.minutes) do
      NovelTagging.joins(:novel_tag, :novel).merge(Novel.published)
                  .where(novel_tags: { id: NovelTag.where([:category, :name] => keys).select(:id) })
                  .group("novel_tags.category", "novel_tags.name").count
    end
  end

  def tag_frequency_factor(counts, key)
    Math.log10(10 + counts.fetch(key, 0))
  end

  def popular_ids
    Rails.cache.fetch(["novel-popular-recall-v1", Novel.available_ratings.keys], expires_in: 5.minutes) do
      NovelEngagement.where(novel_id: Novel.readable.select(:id)).group(:novel_id).order(Arel.sql(<<~SQL.squish))
        LN(1 + COUNT(read_at)) * 0.12 + LN(1 + COUNT(favorited_at)) * 0.32
        + ((COALESCE(SUM(rating), 0) + 15.0) / (COUNT(rating) + 5) - 3) * 0.45 DESC, novel_id DESC
      SQL
        .limit(480).pluck(:novel_id)
    end
  end

  def diversify(candidates, limit, random)
    selected = []
    [limit, candidates.size].min.times do |position|
      recent = selected.last(DIVERSITY_WINDOW)
      explore = (position + 1) % 5 == 0
      shortlist = candidates.each_index.max_by(explore ? 6 : 1) do |i|
        book, tags, series, score = candidates[i]
        similarity = recent.map do |other, other_tags, other_series, _|
          shared = (tags & other_tags).size
          union_size = tags.size + other_tags.size - shared
          overlap = union_size.zero? ? 0.0 : shared.to_f / union_size
          [overlap, (0.8 if book.author_id == other.author_id), (1.0 if series.intersect?(other_series))].compact.max
        end.max || 0.0
        [score - DIVERSITY_PENALTY * similarity, book.published_at.to_i, book.id]
      end
      index = explore ? shortlist.sample(random: random) : shortlist.first
      selected << candidates.delete_at(index)
    end
    selected.map(&:first)
  end

  def weighted_feedback(weight, at, recommended_at)
    weight *= decay(at, 180.days)
    return weight unless weight.positive? && recommended_at && at&.between?(recommended_at, recommended_at + 14.days)

    weight * 1.6
  end

  def decay(at, half_life)
    at ? 2.0**(-[(@now - at).to_f, 0.0].max / half_life.to_i) : 0.0
  end

  def history
    @history ||= NovelEngagement.where(user_id: @user.id)
                                .order(Arel.sql("GREATEST(read_at, rated_at, reacted_at, favorited_at) DESC NULLS LAST"))
                                .limit(250).index_by(&:novel_id)
  end
end
