# frozen_string_literal: true

# Artist identities live in their own namespace. A remote user id is never a local tag id.
class P6Author
  STATS_TTL = 1.minute
  LIKES_SUM = Arel.sql("COALESCE(SUM(posts.up_score + COALESCE((upstream_mirror_posts.upstream_data #>> '{score,up}')::integer, 0)), 0)")
  private_constant :STATS_TTL, :LIKES_SUM

  def self.stats_for(actors, safe_mode:, cached_only: false)
    keys = actors.uniq(&:key).to_h { |actor| [actor.key, ["p6-author-stats-v1", actor.key, safe_mode]] }
    return {} if keys.empty?

    cached = Rails.cache.read_multi(*keys.values)
    missing = actors.uniq(&:key).reject { |actor| cached.key?(keys.fetch(actor.key)) }
    unless missing.empty? || cached_only
      fresh = query_stats(missing, safe_mode: safe_mode)
      writes = fresh.to_h { |key, value| [keys.fetch(key), value] }
      Rails.cache.write_multi(writes, expires_in: STATS_TTL)
      cached.merge!(writes)
    end

    keys.transform_values { |cache_key| cached.fetch(cache_key, { count: nil, likes: nil }) }
  end

  def self.query_stats(actors, safe_mode:)
    scope = Post.where(is_deleted: false).left_joins(:upstream_mirror_post)
    scope = scope.where(rating: "s") if safe_mode
    results = actors.to_h { |actor| [actor.key, { count: 0, likes: 0 }] }
    artist_actors, user_actors = actors.partition(&:tag)

    if user_actors.any?
      ids = user_actors.map { |actor| actor.user.id }
      scope.where(uploader_id: ids).group(:uploader_id)
           .pluck(:uploader_id, Arel.sql("COUNT(*)"), LIKES_SUM).each do |id, count, likes|
        results[id.to_s] = { count: count, likes: likes }
      end
    end

    if artist_actors.any?
      # The lateral aggregate keeps the existing GIN lookup for each tag while
      # returning all requested artists in one statement.
      totals = scope.where("string_to_array(posts.tag_string, ' ') @> ARRAY[tags.name]::text[]")
                    .select(Arel.sql("COUNT(*) AS post_count"), Arel.sql("#{LIKES_SUM} AS likes"))
      Tag.where(id: artist_actors.map { |actor| actor.tag.id })
         .joins("CROSS JOIN LATERAL (#{totals.to_sql}) AS author_stats")
         .pluck(:id, Arel.sql("author_stats.post_count"), Arel.sql("author_stats.likes")).each do |id, count, likes|
        results["artist-#{id}"] = { count: count, likes: likes }
      end
    end

    results
  end
  private_class_method :query_stats

  def self.payloads_for(actors, viewer, routes, cached_stats_only: false)
    stats = stats_for(actors, safe_mode: CurrentUser.safe_mode?, cached_only: cached_stats_only)
    user_actors = actors.reject(&:tag)
    users = actors.filter_map { |actor| actor.user&.id }.uniq
    artist_names = Artist.where(linked_user_id: user_actors.map { |actor| actor.user.id }).pluck(:linked_user_id, :name).group_by(&:first)
    tags_by_name = Tag.where(name: artist_names.values.flatten(1).map(&:last), category: Tag.categories.artist).index_by(&:name)
    subscriptions = actors.to_h do |actor|
      tags = actor.tag ? [actor.tag] : artist_names.fetch(actor.user.id, []).filter_map { |_, name| tags_by_name[name] }
      [actor.key, tags]
    end
    tag_ids = subscriptions.values.flatten.map(&:id).uniq
    followers = TagSubscription.where(tag_id: tag_ids).group(:tag_id).distinct.count(:user_id)
    following = TagSubscription.joins(:tag).where(user_id: users, tags: { category: Tag.categories.artist }).group(:user_id).count
    viewer_tags = TagSubscription.where(user_id: viewer.id, tag_id: tag_ids).pluck(:tag_id).to_set

    actors.to_h do |actor|
      tags = subscriptions.fetch(actor.key)
      ids = tags.map(&:id)
      follower_count = if ids.size <= 1
        followers.fetch(ids.first, 0)
      else
        TagSubscription.where(tag_id: ids).distinct.count(:user_id)
      end
      relationship = { follower_count: follower_count, following_count: following.fetch(actor.user&.id, 0),
                       following: ids.any? { |id| viewer_tags.include?(id) } }
      [actor.key, actor.json(viewer, routes, stats: stats.fetch(actor.key), subscriptions: tags, relationship: relationship)]
    end
  end

  def self.find(key)
    key = key.to_s
    if key.match?(/\Aartist-\d+\z/)
      new(tag: Tag.where(category: Tag.categories.artist).find(key.delete_prefix("artist-")))
    elsif key.match?(/\A\d+\z/)
      new(user: User.find(key))
    else
      raise ActiveRecord::RecordNotFound
    end
  end

  def self.for_post(post)
    for_posts([post]).fetch(post.id)
  end

  def self.for_posts(posts)
    names = posts.flat_map(&:tag_array).uniq
    excluded = Post::NON_ARTIST_TAGS + Post::NON_KNOWN_ARTIST_TAGS + Post::ACCOUNTABILITY_TAGS
    tags = Tag.where(name: names, category: Tag.categories.artist).where.not(name: excluded)
              .select(:id, :name, :post_count).index_by(&:name)
    artists = Artist.where(name: tags.keys).where.not(linked_user_id: nil).includes(:linked_user).index_by(&:name)

    posts.to_h do |post|
      tag = post.tag_array.filter_map { |name| tags[name] }.min_by do |entry|
        [artists.key?(entry.name) ? 0 : 1, -entry.post_count, entry.name]
      end
      actor = tag ? new(tag: tag, user: artists[tag.name]&.linked_user) : new(user: post.uploader)
      [post.id, actor]
    end
  end

  attr_reader :tag, :user

  def initialize(tag: nil, user: (Artist.find_by(name: tag.name)&.linked_user if tag))
    @tag = tag
    @user = user
  end

  def key
    tag ? "artist-#{tag.id}" : user.id.to_s
  end

  def name
    tag ? tag.name.tr("_", " ") : user.pretty_name
  end

  def subscription_tags
    @subscription_tags ||= if tag
      [tag]
    elsif user
      names = user.artists.pluck(:name)
      Tag.where(name: names, category: Tag.categories.artist).to_a
    else
      []
    end
  end

  def posts
    if tag
      Post.where("string_to_array(posts.tag_string, ' ') @> ARRAY[?]::text[]", tag.name)
    else
      Post.where(uploader_id: user.id)
    end
  end

  def following?(viewer)
    subscription_tags.any? && TagSubscription.where(user_id: viewer.id, tag_id: subscription_tags.map(&:id)).exists?
  end

  def follow!(viewer, enabled)
    raise ArgumentError, "这个账号尚未关联可订阅的作者词条。" if subscription_tags.empty?
    if enabled
      TagSubscription.subscribe!(viewer, subscription_tags.map(&:name))
      raise ArgumentError, "作者订阅数量已达上限。" unless following?(viewer)
    else
      TagSubscription.where(user_id: viewer.id, tag_id: subscription_tags.map(&:id)).destroy_all
    end
    following?(viewer)
  end

  def json(viewer, routes, stats: nil, subscriptions: subscription_tags, relationship: nil)
    stats ||= self.class.stats_for([self], safe_mode: CurrentUser.safe_mode?).fetch(key)
    tag_ids = subscriptions.map(&:id)
    avatar = UserAvatarUrlCache.get(user)&.last
    {
      id: key, uid: key, nickname: name, signature: user&.profile_about.to_s.first(300),
      profile: tag ? routes.posts_path(tags: tag.name) : routes.user_path(user),
      panel: routes.p6_profile_path(key),
      avatar_168x168: { url_list: [avatar].compact }, avatar_300x300: { url_list: [avatar].compact },
      cover_url: [{ url_list: [] }], white_cover_url: [{ url_list: [] }],
      following_count: relationship ? relationship[:following_count] : following_count,
      follower_count: relationship ? relationship[:follower_count] : TagSubscription.where(tag_id: tag_ids).distinct.count(:user_id),
      aweme_count: stats[:count], total_favorited: stats[:likes],
      follow_status: (relationship ? relationship[:following] : following?(viewer)) ? 1 : 0,
      follow_url: tag_ids.any? ? routes.p6_author_follow_path(key) : nil,
      artist_tags: subscriptions.map(&:name), certification: "", ip_location: "",
    }
  end

  def following_count
    return 0 unless user

    TagSubscription.joins(:tag).where(user_id: user.id, tags: { category: Tag.categories.artist }).count
  end
  private :following_count

  def recommendations(viewer, limit: 12)
    own_names = subscription_tags.map(&:name)
    own_tags = posts.where(is_deleted: false).order(id: :desc).limit(40).pluck(:tag_string)
                    .flat_map(&:split).tally.sort_by { |_, count| -count }.first(30).map(&:first)
    preference = RecommendationProfile.new(viewer).top_tags(20).map(&:first)
    topics = (preference & own_tags).presence || preference.presence || own_tags
    return [] if topics.empty?

    scope = Post.where(is_deleted: false).where("string_to_array(posts.tag_string, ' ') && ARRAY[?]::text[]", topics.first(20))
    scope = scope.where(rating: "s") if CurrentUser.safe_mode?
    followed = TagSubscription.where(user_id: viewer.id).pluck(:tag_id).to_set
    scores = {}
    scope.order(id: :desc).limit(300).each do |post|
      overlap = (post.tag_string.split & topics).length.fdiv([post.tag_string.split.length, 1].max**0.5)
      post.subscribable_artist_tags.each do |candidate|
        next if own_names.include?(candidate.name) || followed.include?(candidate.id)
        scores[candidate.id] = [scores[candidate.id].to_f, overlap].max
      end
    end
    ids = scores.sort_by { |id, score| [-score, id] }.first(limit).map(&:first)
    tags = Tag.where(id: ids).index_by(&:id)
    ids.filter_map { |id| self.class.new(tag: tags[id]) if tags[id] }
  end
end
