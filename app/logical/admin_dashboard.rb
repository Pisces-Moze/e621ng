# frozen_string_literal: true

class AdminDashboard
  def media_tags
    Tag.where("post_count + COALESCE(mirrored_post_count, 0) > 0")
       .order(Arel.sql("post_count + COALESCE(mirrored_post_count, 0) DESC, id ASC")).limit(12)
       .map { |tag| [tag.name, tag.display_post_count] }
  end

  def novel_totals
    {
      "已发布" => Novel.published.count,
      "待审核" => Novel.awaiting_review.count,
      "草稿" => Novel.where(review_status: "draft").count,
      "已退回" => Novel.where(review_status: "rejected").count,
      "阅读数" => NovelEngagement.where.not(read_at: nil).count,
      "评分数" => NovelEngagement.where.not(rating: nil).count,
    }
  end

  def novel_tags
    Novel.published.joins(<<~SQL.squish)
      CROSS JOIN LATERAL jsonb_each(COALESCE(published_data -> 'tag_groups',
        jsonb_build_object('general', COALESCE(published_data -> 'tags', '[]'::jsonb)))) AS groups(category, tags)
      CROSS JOIN LATERAL jsonb_array_elements_text(groups.tags) AS labels(name)
    SQL
      .group("groups.category", "labels.name").order(Arel.sql("count(*) DESC, groups.category, labels.name")).limit(12)
      .pluck("groups.category", "labels.name", Arel.sql("count(*)"))
      .map { |category, name, count| ["#{Novel::TAG_CATEGORIES.fetch(category)} · #{name}", count] }
  end

  def novel_ratings
    counts = NovelEngagement.where.not(rating: nil).group(:rating).count
    (1..5).map { |rating| ["#{rating} 分", counts.fetch(rating, 0)] }
  end

  def profile_charts(user, section)
    return {} unless user

    if section == "novels"
      topics, authors = NovelRecommendations.new(user).weights.values_at(:topics, :authors)
      names = User.where(id: authors.keys).pluck(:id, :name).to_h
      {
        "小说标签权重" => topics.to_h { |(category, name), weight| ["#{Novel::TAG_CATEGORIES.fetch(category)} · #{name}", weight] },
        "小说作者权重" => authors.transform_keys { |id| names.fetch(id, "##{id}") },
      }
    else
      profile = RecommendationProfile.new(user)
      rating_names = { "s" => "安全", "q" => "可疑", "e" => "限制" }
      {
        "标签权重" => profile.tags,
        "作者权重" => profile.authors,
        "内容分级权重" => profile.ratings.transform_keys { |rating| rating_names.fetch(rating, rating) },
      }
    end.transform_values { |weights| weights.reject { |_, value| value.round(2).zero? }.sort_by { |name, value| [-value.abs, name] }.first(10) }
  end

  def disks
    storage = UpstreamMirror::Storage.new
    storage.mounts.map do |mount|
      path = mount.fetch("path")
      space = storage.space(path)
      cache = storage.cache_usage(path) if space
      [path, space, cache]
    end
  end

  def tag_aliases
    TagAlias.where(status: "pending", upstream_id: nil).includes(forum_post: :votes).order("id desc").limit(100)
  end

  def tag_implications
    TagImplication.where(status: "pending", upstream_id: nil).includes(forum_post: :votes).order("id desc").limit(100)
  end

  def update_requests
    BulkUpdateRequest.where(status: "pending").includes(forum_post: :votes).order("id desc")
  end

  def forum_topics
    ForumTopic.search(category_id: 1).order("id desc").limit(20)
  end
end
