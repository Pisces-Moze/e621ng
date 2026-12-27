# frozen_string_literal: true

class RecommendationsController < ApplicationController
  before_action :member_only, only: :dwell

  PAGE_SIZE = 40
  CANDIDATE_LIMIT = 160
  MATCH_LIMIT = 80
  INDIVIDUAL_TOPIC_LIMIT = 24
  MAX_PAGES = 12

  def index
    user = CurrentUser.user
    @tags = params[:tags].is_a?(String) ? params[:tags].strip : ""

    # 1) URL 里带了 list：直接渲染冻结结果（F5、前进后退、分页都走这里）
    if params[:list].present? && params[:refresh].blank?
      ids = RecommendationList.ids(params[:list])
      return render_recommendations(ids, token: params[:list]) if ids.any?
    # 2) 没有 list 且不是显式刷新：复用本次会话记住的那份（普通刷新不重算）
    elsif params[:refresh].blank?
      remembered = remembered_list
      ids = RecommendationList.ids(remembered)
      return redirect_to recommendations_path(list: remembered, tags: @tags.presence) if ids.any?
    end

    # 3) 首次进入或点击刷新：重新计算并冻结，然后重定向到带 token 的 URL
    ids = recommendation_ids(user)

    if ids.empty?
      @posts = Danbooru::Paginator::PaginatedArray.new([], pagination_mode: :numbered, current_page: 1,
                                                       records_per_page: PAGE_SIZE, total_count: 0)
      @recommendation_list_token = nil
      @recommendation_tokens = {}
      @related_tags = []
      load_preferences
      return
    end

    token = RecommendationList.store(ids)
    remember_list(token)
    redirect_to recommendations_path(list: token, tags: @tags.presence)
  end

  def dwell
    duration = Integer(params[:milliseconds].to_s, exception: false)
    recorded = RecommendationVisit.record_dwell(CurrentUser.user, params[:token], duration)
    head(recorded ? :no_content : :unprocessable_content)
  end

  private

  def delivery_history
    @delivery_history ||= RecommendationHistory.new(CurrentUser.user)
  end

  def recommendation_ids(user)
    explicit_order = @tags.present? && TagQuery.has_metatag?(@tags, "order")
    profile = recommendation_profile(user) unless explicit_order
    Cache.write(preference_key, preferences(profile), expires_in: 10.minutes) if profile
    discovery = {}
    if @tags.empty?
      discovery = RecommendationDiscovery.from_favorites(user.id, profile.discovery_seeds)
      candidates = Post.where(id: (candidate_ids(profile) | discovery.keys)).to_a
    elsif explicit_order
      candidates = Post.tag_match(@tags).limit(CANDIDATE_LIMIT).to_a
    else
      candidates = %w[created score].flat_map do |order|
        Post.tag_match("#{@tags} order:#{order}").limit(CANDIDATE_LIMIT).to_a
      end
    end
    candidates = candidates.uniq(&:id)
    touched = Favorite.where(user_id: user.id, post_id: candidates.map(&:id)).pluck(:post_id).to_set
    touched.merge(PostVote.where(user_id: user.id, post_id: candidates.map(&:id), score: [-1, 1]).pluck(:post_id))
    eligible = candidates.select { |post| !touched.include?(post.id) && eligible_post?(post, user) }
    return eligible.first(MAX_PAGES * PAGE_SIZE).map(&:id) if explicit_order

    served = @tags.empty? || params[:refresh] == "1" ? delivery_history.recent : []
    ranked = profile.rank(eligible, discovery: discovery, served: served,
                          refresh: params[:refresh] == "1", diversify: @tags.empty?)
    ranked = mix_cold_start(ranked) if @tags.empty? && profile.cold_start?
    ranked.first(MAX_PAGES * PAGE_SIZE).map(&:id)
  end

  def render_recommendations(ids, token:)
    page = params[:page].to_s.to_i.clamp(1, [(ids.size.to_f / PAGE_SIZE).ceil, 1].max)
    page_ids = ids.slice((page - 1) * PAGE_SIZE, PAGE_SIZE) || []
    user = CurrentUser.user
    records = Post.where(id: page_ids).includes(:upstream_mirror_post)
                  .select { |post| eligible_post?(post, user) }.index_by(&:id)
    entries = page_ids.filter_map { |id| records[id] }
    delivery_history.record(entries)
    @posts = Danbooru::Paginator::PaginatedArray.new(entries, pagination_mode: :numbered, current_page: page,
                                                     records_per_page: PAGE_SIZE, total_count: ids.size)
    @recommendation_list_token = token
    @recommendation_tokens = @posts.to_h { |post| [post.id, RecommendationVisit.token(CurrentUser.user, post)] }
    names = RelatedTagCalculator.calculate_from_posts_to_array(@posts).map(&:first)
    @related_tags = Tag.where(name: names).index_by(&:name).values_at(*names).compact
    load_preferences
  end

  def remembered_list
    lists = session["recommendation_lists_v3"]
    lists.is_a?(Hash) ? lists[@tags].presence : nil
  end

  def remember_list(token)
    lists = session["recommendation_lists_v3"]
    lists = {} unless lists.is_a?(Hash)
    lists = lists.stringify_keys
    lists.delete(@tags)
    lists[@tags] = token
    session["recommendation_lists_v3"] = lists.to_a.last(20).to_h
  end

  def recommendation_profile(user)
    RecommendationProfile.for_feed(user)
  end

  def candidate_ids(profile)
    topics = profile.top_tags(20)
    strongest_topics = topics.first(3) + topics.drop(3).sample(4)
    pairs = strongest_topics.first(3).combination(2).to_a
    pairs |= strongest_topics.drop(1).each_slice(2).select { |pair| pair.size == 2 }
    candidates = pairs.flat_map do |names|
      Post.tag_match("#{names.join(' ')} order:created", free_tags_count: names.size + 1).limit(MATCH_LIMIT).ids
    end
    if (best_pair = pairs.first)
      query = "#{best_pair.join(' ')} date:<#{6.months.ago.to_date.iso8601} order:score"
      candidates.concat(Post.tag_match(query, free_tags_count: best_pair.size + 2).limit(MATCH_LIMIT).ids)
    end
    strongest_topics.each do |name|
      candidates.concat(Post.tag_match("#{name} order:created", free_tags_count: 2).limit(INDIVIDUAL_TOPIC_LIMIT).ids)
    end
    if params[:refresh] == "1"
      # Retrieve different slices of the catalog instead of only reshuffling
      # the same top-scoring ids. Keep an unfiltered route for cold starts.
      [strongest_topics.drop(1), profile.top_authors(12).sample(5), []].uniq.each do |names|
        query = (names.map { |name| "~#{name}" } << "order:created").join(" ")
        result = Post.tag_match(query, free_tags_count: names.size + 1)
        result.search.definition.update(from: rand(1..8) * MATCH_LIMIT) if result.is_a?(DocumentStore::Response)
        candidates.concat(result.limit(MATCH_LIMIT).ids)
      end
    end
    [profile.top_authors, profile.top_tags].reject(&:empty?).each do |names|
      query = names.map { |name| "~#{name}" }.join(" ")
      candidates.concat(Post.tag_match("#{query} order:score", free_tags_count: names.size + 1).limit(MATCH_LIMIT).ids)
    end
    candidates.concat(shared_candidate_ids)
  end

  def shared_candidate_ids
    key = ["recommendation-candidates-v2", CurrentSite.id, CurrentUser.safe_mode?, CurrentSite.required_tags]
    Cache.fetch(key, expires_in: 10.minutes) do
      month = 1.month.ago.to_date.iso8601
      classic = 6.months.ago.to_date.iso8601
      ["order:created", "date:>=#{month} order:score", "date:<#{classic} order:score"].flat_map do |query|
        Post.tag_match(query, free_tags_count: 2).limit(MATCH_LIMIT).ids
      end.uniq
    end
  end

  def mix_cold_start(ranked)
    cutoff = 6.months.ago
    classics, others = ranked.partition { |post| post.created_at < cutoff }
    mixed = []
    until classics.empty? || others.empty?
      mixed.concat(others.shift(3))
      mixed << classics.shift
    end
    mixed + others + classics
  end

  def eligible_post?(post, user)
    !post.is_deleted? && post.visible? && Security::Lockdown.post_visible?(post, user) &&
      (!CurrentUser.safe_mode? || post.rating == "s") &&
      (CurrentSite.required_tags.empty? || (CurrentSite.required_tags - post.tag_array).empty?)
  end

  def preference_key
    ["recommendation-preferences-v2", CurrentUser.id, CurrentSite.id, CurrentUser.safe_mode?, CurrentSite.required_tags]
  end

  def preferences(profile)
    [profile.top_authors(5), profile.top_tags(8)]
  end

  def load_preferences
    @preference_authors, @preference_tags = Cache.fetch(preference_key, expires_in: 10.minutes) do
      preferences(RecommendationProfile.new(CurrentUser.user))
    end
  end
end
