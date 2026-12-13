# frozen_string_literal: true

class RecommendationProfile
  HISTORY_LIMIT = 800
  LIKE_WEIGHT = 5.0
  DISLIKE_WEIGHT = -7.0
  FAVORITE_WEIGHT = 8.0
  RECOMMENDATION_BONUS = 1.6
  DIVERSITY_WINDOW = 24
  SHORT_VIEW_MS = 3_000
  MIN_QUICK_SKIPS = 3

  attr_reader :authors, :tags, :ratings, :discovery_seeds

  def self.literal_tag?(name)
    name.match?(/\A[^\s:!~*?{},]+\z/) && !name.start_with?("-") && name.bytesize <= 160
  end

  def initialize(user, short_video: false)
    @user = user
    @short_video = short_video
    @liked_creators = Hash.new(0.0)
    @now = Time.current
    @authors = Hash.new(0.0)
    @tags = Hash.new(0.0)
    @ratings = Hash.new(0.0)
    @viewed = {}
    @tag_evidence = Hash.new(0)
    build
  end

  def top_authors(limit = 8)
    strongest(authors, limit)
  end

  def top_tags(limit = 16)
    strongest(tags, limit)
  end

  def cold_start?
    [authors, tags, ratings].all? { |weights| weights.values.all?(&:zero?) }
  end

  def score(post, display_score: post.display_score)
    names = post.tag_array
    matched_authors = names.sum { |name| Math.asinh(authors[name] / 3.0) }.clamp(-2.5, 2.5)
    matched_tags = names.sum { |name| topic_strength(name) }
    focus = preferred_topics
    overlap = names.select { |name| focus.key?(name) }
    coverage = overlap.sum { |name| focus.fetch(name) } / [focus.values.sum, 2.0].max
    multi_tag_bonus = 2.25 * Math.log2([overlap.size, 1].max)
    joint = [matched_authors, matched_tags].min.clamp(0.0, 5.0)
    popularity = Math.log(1 + display_score.to_i.clamp(0, 1_000)) * 0.16
    recency = 0.65 * decay(post.created_at, 45.days)
    seen_penalty = @viewed[post.id] ? 2.8 * decay(@viewed.fetch(post.id), 120.days) : 0.0

    creator_bonus = @short_video ? names.sum { |name| @liked_creators[name] }.clamp(0, 2.4) : 0.0
    creator_bonus + 1.8 * matched_authors + matched_tags + 1.5 * joint + 3.0 * coverage + multi_tag_bonus +
      0.35 * Math.asinh(ratings[post.rating]) + popularity + recency - seen_penalty
  end

  # Bounded MMR reranking. Only nearby candidates can trade places.
  def rank(posts, discovery: {})
    ids = posts.map(&:id)
    @viewed = RecommendationVisit.where(user_id: @user.id, post_id: ids).pluck(:post_id, :seen_at).to_h
    candidate_tags = posts.flat_map(&:tag_array).uniq
    artists = (candidate_tags - @history_tag_categories.keys).each_slice(2_000).flat_map do |names|
      Tag.where(category: Tag.categories.artist, name: names).pluck(:name)
    end.to_set
    candidate_tags.each { |name| artists.add(name) if @history_tag_categories[name] == Tag.categories.artist }
    # Only scoring needs upstream metadata. Avoid loading comments, tags and other JSON for every candidate.
    upstream_totals = UpstreamMirrorPost.where(native_post_id: ids)
                                       .pluck(:native_post_id, Arel.sql("upstream_data #>> '{score,total}'")).to_h
    scores = posts.to_h do |post|
      peer_count = discovery.fetch(post.id, 0)
      bonus = [0.55 * Math.log2(peer_count + 1), 1.5].min
      display_score = post.score && post.score + upstream_totals[post.id].to_i
      [post.id, score(post, display_score: display_score) + bonus]
    end
    topics = posts.to_h { |post| [post.id, post.tag_array & preferred_topics.keys] }
    creators = posts.to_h { |post| [post.id, post.tag_array.select { |name| artists.include?(name) }] }
    candidates = posts.sort_by { |post| [-scores.fetch(post.id), -post.id] }
    selected = []
    recent = []
    recent_artists = []
    until candidates.empty?
      index = candidates.first(DIVERSITY_WINDOW).each_with_index.max_by do |post, _|
        names = topics.fetch(post.id)
        similarity = recent.map do |previous|
          overlap = (names & previous).size
          overlap.fdiv([names.size + previous.size - overlap, 1].max)
        end.max || 0.0
        repeated = recent_artists.count { |previous| creators.fetch(post.id).intersect?(previous) }
        scores.fetch(post.id) - 0.9 * similarity - 0.8 * Math.log2(1 + repeated)
      end.last
      post = candidates.delete_at(index)
      selected << post
      recent << topics.fetch(post.id)
      recent_artists << creators.fetch(post.id)
      recent.shift if recent.size > 4
      recent_artists.shift if recent_artists.size > 6
    end
    selected
  end

  # Keep a rolling majority of qualified topic matches near the top when available.
  # Reserve no slots when there is no meaningful positive topic evidence.
  def blend_preferred(ranked)
    strongest = top_tags(8)
    return ranked if strongest.empty?

    threshold = topic_strength(strongest.first) * 0.3
    focus = strongest.select { |name| topic_strength(name) >= threshold }.to_set
    seen_before = @viewed
    matches = ranked.select do |post|
      !seen_before.key?(post.id) && post.tag_array.any? { |name| focus.include?(name) } &&
        post.tag_array.sum { |name| topic_strength(name) }.positive?
    end
    selected = Set.new
    remaining = ranked.each
    preferred = matches.each
    ranked.each_index.map do |index|
      source = index % 5 < 3 ? preferred : remaining
      post = next_unselected(source, selected) || next_unselected(remaining, selected)
      selected.add(post.id)
      post
    end
  end

  private

  def next_unselected(source, selected)
    loop do
      post = source.next
      return post unless selected.include?(post.id)
    end
    nil
  end

  def visit_weight(visit)
    return 0.0 unless visit
    return 0.10 * decay(visit.seen_at, 30.days) if visit.dwell_ms.nil?
    return 0.0 if visit.dwell_ms < SHORT_VIEW_MS

    seconds = visit.dwell_ms / 1000.0
    weight = 0.4 + 0.65 * Math.log(1 + (seconds - 3) / 4)
    measured_at = [visit.seen_at, visit.dwell_on&.in_time_zone("UTC")&.end_of_day].compact.min
    weight * decay(measured_at, 30.days)
  end

  def preferred_topics
    @preferred_topics ||= top_tags(12).index_with { |name| topic_strength(name) }
  end

  def topic_strength(name)
    evidence = @tag_evidence[name]
    confidence = tags[name].positive? ? 0.55 + 0.45 * evidence.fdiv(evidence + 2) : 1.0
    Math.asinh(tags[name]) * confidence
  end

  def build
    visits = RecommendationVisit.where(user_id: @user.id, seen_at: 180.days.ago..)
                                .order(seen_at: :desc).limit(HISTORY_LIMIT).index_by(&:post_id)
    favorites = Favorite.where(user_id: @user.id).order(created_at: :desc).limit(HISTORY_LIMIT).pluck(:post_id, :created_at).to_h
    votes = PostVote.where(user_id: @user.id, score: [-1, 1]).order(id: :desc).limit(HISTORY_LIMIT)
                    .pluck(:post_id, :score, :updated_at).to_h { |id, score, at| [id, [score, at]] }
    searches = RecommendationSearch.where(user_id: @user.id)
    recent = (180.days.ago..)
    searches = searches.where(seen_at: recent).or(searches.where(excluded_at: recent))
                       .order(Arel.sql("GREATEST(seen_at, excluded_at) DESC")).limit(200).to_a
    video_views = if @short_video
      P6VideoView.where(user_id: @user.id, updated_at: 45.days.ago..).order(updated_at: :desc)
                 .limit(HISTORY_LIMIT).to_a.group_by(&:post_id)
    else
      {}
    end
    posts = Post.where(id: visits.keys | favorites.keys | votes.keys | video_views.keys).reject do |post|
      !post.visible? || !Security::Lockdown.post_visible?(post, @user) ||
        (CurrentUser.safe_mode? && post.rating != "s") ||
        (!CurrentSite.required_tags.empty? && (CurrentSite.required_tags - post.tag_array).any?)
    end
    known = tag_metadata(posts.flat_map(&:tag_array) | searches.map(&:tag_name))
    @history_tag_categories = known.transform_values(&:category)
    @viewed = visits.transform_values(&:seen_at)
    allowed_ids = posts.map(&:id).to_set
    @discovery_seeds = (favorites.keys + votes.filter_map { |id, (score, _)| id if score.positive? })
                       .uniq.select { |id| allowed_ids.include?(id) }.first(4)
    quick_skips = Hash.new { |hash, name| hash[name] = [] }
    recent_days = ((@now - 14.days).utc.to_date..@now.utc.to_date)
    video_outcomes = Hash.new { |h, tag| h[tag] = [] }

    posts.each do |post|
      visit = visits[post.id]
      weight = visit_weight(visit)
      if visit&.dwell_ms && visit.dwell_ms < SHORT_VIEW_MS && recent_days.cover?(visit.dwell_on) &&
         !favorites.key?(post.id) && !votes.key?(post.id)
        post.tag_array.each { |name| quick_skips[name] << visit.dwell_on }
      end
      if (favorite_at = favorites[post.id])
        weight += FAVORITE_WEIGHT * decay(favorite_at, 365.days) * feedback_bonus(visit, favorite_at)
      end
      if (vote = votes[post.id])
        score, at = vote
        vote_weight = score.positive? ? LIKE_WEIGHT * feedback_bonus(visit, at) : DISLIKE_WEIGHT
        weight += vote_weight * decay(at, 365.days)
      end
      if @short_video
        feedback = (favorites.key?(post.id) ? 0.65 : 0.0) + (votes.dig(post.id, 0) == 1 ? 0.75 : 0.0)
        feedback_at = [favorites[post.id], votes.dig(post.id, 1)].compact.max
        post.tag_array.each do |name|
          @liked_creators[name] += feedback * decay(feedback_at, 150.days) if feedback.positive? && known[name]&.category == Tag.categories.artist
        end
        if (plays = video_views[post.id]).present? && post.is_video?
          play = plays.max_by(&:played_ms)
          signal = P6VideoView.engagement(play.played_ms, post.duration)
          bonus = { complete: 2.0, long: 1.7, valid: 0.85, brief: 0.15 }.fetch(signal, 0.0)
          weight += bonus * decay(play.updated_at, 21.days)
          if signal != :unknown && recent_days.cover?(play.watched_on) && !favorites.key?(post.id) && !votes.key?(post.id)
            post.tag_array.each { |name| video_outcomes[name] << [signal, play.watched_on] }
          end
        end
      end
      add_post(post, weight, known)
    end
    quick_skips.each do |name, days|
      next if days.size < MIN_QUICK_SKIPS || days.uniq.size < 2 || known[name]&.category == Tag.categories.artist

      add_tag(known[name], -[0.25 * (days.size - MIN_QUICK_SKIPS + 1), 1.0].min)
    end

    # Use distinct works across multiple days before lowering a topic.
    # Positive interactions override a short play, and a small prior tempers sparse rates.
    video_outcomes.each do |name, outcomes|
      skips = outcomes.select { |signal, _| signal == :skip }
      next if skips.size < MIN_QUICK_SKIPS || skips.map(&:last).uniq.size < 2
      next if known[name]&.category == Tag.categories.artist

      rate = (skips.size + 1).fdiv(outcomes.size + 4)
      penalty = ((rate - 0.35) * 2 * skips.size.fdiv(skips.size + 3)).clamp(0, 0.8)
      add_tag(known[name], -penalty)
    end

    searches.each do |search|
      weight = 2 * Math.log(1 + search.hits) * decay(search.seen_at, 45.days)
      if search.excluded_hits >= 2
        weight -= 2.5 * Math.log(search.excluded_hits) * decay(search.excluded_at, 45.days)
      end
      add_tag(known[search.tag_name], weight, evidence: search.hits)
    end
  end

  def tag_metadata(names)
    names.each_slice(2_000).each_with_object({}) do |batch, known|
      Tag.where(name: batch).select(:name, :category, :post_count, :mirrored_post_count).each { |tag| known[tag.name] = tag }
    end
  end

  def add_post(post, weight, known)
    @ratings[post.rating] += weight
    share = weight / Math.sqrt([post.tag_array.size, 1].max)
    artist_count = post.tag_array.count { |name| known[name]&.category == Tag.categories.artist }
    post.tag_array.each do |name|
      tag = known[name]
      weighted_share = tag&.category == Tag.categories.artist ? weight / Math.sqrt(artist_count) : share
      add_tag(tag, weighted_share, evidence: (weight >= 0.4 ? 1 : 0))
    end
  end

  def add_tag(tag, weight, evidence: 0)
    return unless tag && self.class.literal_tag?(tag.name)
    return if tag.category.in?([Tag.categories.meta, Tag.categories.invalid, Tag.categories.contributor])

    if tag.category == Tag.categories.artist
      @authors[tag.name] += weight
    else
      @tags[tag.name] += weight / Math.log10(10 + tag.display_post_count.clamp(0, 10_000_000))
      @tag_evidence[tag.name] += evidence
    end
  end

  def feedback_bonus(visit, action_at)
    since = visit&.recommended_at
    since && action_at.between?(since, since + 14.days) ? RECOMMENDATION_BONUS : 1.0
  end

  def decay(timestamp, half_life)
    2.0 ** (-[(@now - timestamp).to_f, 0.0].max / half_life.to_i)
  end

  def strongest(weights, limit)
    weights.keys.select { |name| weights[name].positive? }
           .sort_by { |name| [-(weights.equal?(@tags) ? topic_strength(name) : weights[name]), name] }.first(limit)
  end
end
