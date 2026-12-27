# frozen_string_literal: true

class P6Controller < RecommendationsController
  layout false
  skip_before_action :require_site_account
  before_action -> { require_site_account(redirect_browser: false) }
  before_action :member_only
  before_action :no_store

  content_security_policy only: :index do |policy|
    policy.img_src(*policy.img_src, "blob:")
    policy.media_src(*policy.media_src, "blob:")
  end

  CHANNELS = { "recommended" => "推荐", "hot" => "热门", "latest" => "最新" }.freeze
  BATCH = 12
  # 信息流翻页上限：继承来的 MAX_PAGES 是 12（推荐页面的语义），
  # 对 p6 的无限流来说 12 页 x 12 条 = 144 条就到底了，单独放开。
  P6_MAX_PAGES = 1000

  def index
    @channel = params[:channel].presence_in(CHANNELS.keys) || "recommended"
    return if request.format.html?

    @tags = ""
    page = params[:page].to_s.to_i.clamp(1, P6_MAX_PAGES)
    return render_first_work if params[:early] == "1" && page == 1 && params[:refresh] != "1" &&
      params[:view] == "douyin" && @channel.in?(%w[recommended hot])

    first_id = positive_first_id
    if @channel == "recommended" && CurrentUser.user.is_logged_in?
      @list = session["p6_list_v4"] unless params[:refresh] == "1"
      ids = RecommendationList.ids(@list)
      if ids.empty? && params[:refresh] != "1"
        ids = Rails.cache.read(p6_ranked_ids_key) || []
      end
      if page == 1 && ids.any?
        ids -= delivery_history.recent
        @list = nil
      end
      if ids.empty?
        ids = recommendation_ids(CurrentUser.user)
        Rails.cache.write(p6_ranked_ids_key, ids, expires_in: 20.minutes) if ids.any?
        @list = nil
      end
      if @list.nil? && ids.any?
        @list = RecommendationList.store(ids)
        session["p6_list_v4"] = @list
      end
      ids = ids.excluding(first_id) if first_id
      if ids.empty?
        # 推荐引擎也算不出候选时退化成 latest 直查，不能把空列表发给客户端。
        @posts, more = database_feed("latest", page, first_id: first_id)
      else
        batch = ids.slice((page - 1) * BATCH, BATCH) || []
        records = Post.where(id: batch).includes(:uploader, :upstream_mirror_post).index_by(&:id)
        @posts = batch.filter_map { |id| records[id] }
        more = ids.size > page * BATCH
      end
    else
      # 搜索索引为空时 tag_match 恒为空，直接查库保证 feed 可用。
      @posts, more = database_feed(@channel, page, first_id: first_id)
    end
    @posts.select! { |post| eligible_post?(post, CurrentUser.user) }
    delivery_history.record(@posts) if @channel == "recommended"
    preload_interactions(@posts)
    @next_feed = p6_feed_path(channel: @channel, page: page + 1, list: @list, first_id: first_id) if more && page < P6_MAX_PAGES
    return unless request.format.json?

    if params[:view] == "douyin"
      preload_author_payloads(@posts)
      preload_child_posts(@posts)
      render json: { items: @posts.map { |post| douyin_item(post) }, next: @next_feed && "#{@next_feed}&view=douyin" }
    else
      render json: { html: render_to_string(partial: "p6/cards", formats: [:html]), next: @next_feed }
    end
  end

  def annotations
    post = visible_post
    pending = UpstreamMirror::PostNotes.request(post)
    notes = post.notes.active.order(:id).to_a
    render json: {
      post_id: post.id, md5: post.md5, public_id: post.catalog_key, width: post.image_width, height: post.image_height,
      notes: notes.map { |note|
        { id: note.id, upstream_id: note.upstream_id, post_id: post.id,
          x: note.x, y: note.y, width: note.width, height: note.height, body: note.body,
          html: view_context.format_text(note.body, allow_color: true, max_thumbs: 0) }
      },
      inactive_ids: post.notes.where(is_active: false).where.not(upstream_id: nil).pluck(:id),
      pending: pending, error: post.upstream_mirror_post&.upstream_data&.dig("annotations", "error")
    }
  end

  def comments
    post = visible_post
    count = post.visible_comment_count(CurrentUser.user)
    return render json: { comments: [], count: count, next: nil } if post.is_comment_disabled? && !CurrentUser.is_staff?

    mirror = post.upstream_mirror_post
    if mirror&.archive_key == "" && mirror.upstream_comments.any?
      known = post.comments.where.not(upstream_id: nil).pluck(:upstream_id).to_set
      known.merge(UpstreamCommunityEntry.where(kind: "comments", upstream_id: mirror.upstream_comments.pluck("id")).pluck(:upstream_id))
      snapshots = mirror.upstream_comments.reject { |entry| known.include?(entry["id"].to_i) }
      UpstreamCommunityEntry.ingest("comments", snapshots.map { |entry| entry.merge("post_id" => mirror.upstream_id) })
      UpstreamMirror::CommunityCatalog.project("comments", parent_id: mirror.upstream_id, limit: mirror.upstream_comments.size + 100)
    end
    before = params[:before].to_s.to_i
    refresh_missing_comments(post) if !before.positive? && count.positive?
    records = post.comments.accessible.order(id: :desc).includes(:creator)
    records = records.where(id: ...before) if before.positive?
    rows = records.limit(31).to_a
    visible = rows.first(30)
    Comment.preload_vote_by!(visible, CurrentUser.id)
    UpstreamMirror::Avatars.prepare(visible.map(&:creator))
    entries = visible.map do |entry|
      { id: entry.id, author: entry.creator.pretty_name, profile: p6_profile_path(entry.creator_id),
        avatar: UserAvatarUrlCache.get(entry.creator)&.last,
        body: view_context.format_plaintext(entry.body),
        html: view_context.format_text(entry.body, allow_color: entry.creator.is_privileged?),
        date: entry.created_at.iso8601, score: entry.score, liked: entry.vote_by == 1, our_score: entry.vote_by.to_i,
        vote: comment_votes_path(entry.id, format: :json), own: entry.creator_id == CurrentUser.id }
    end
    entries.sort_by! { |entry| entry[:date].to_s }
    render json: { comments: entries.reverse, count: count,
                   next: (p6_comments_path(post.id, before: rows[29].id) if rows.size > 30) }
  end

  def profile
    actor = P6Author.find(params[:id])
    own = CurrentUser.user.is_logged_in? && actor.tag.nil? && actor.user.id == CurrentUser.id
    tab = params[:tab].presence_in(%w[works liked saved history]) || "works"
    return head :not_found if tab != "works" && !own

    scope = case tab
            when "history"
              ids = RecommendationVisit.where(user_id: CurrentUser.id).order(seen_at: :desc).limit(150).pluck(:post_id)
              Post.where(id: ids)
            when "saved" then Post.where(id: Favorite.where(user_id: CurrentUser.id).select(:post_id))
            when "liked" then Post.where(id: PostVote.where(user_id: CurrentUser.id, score: 1).select(:post_id))
            else actor.posts
            end
    scope = scope.where(rating: "s") if CurrentUser.safe_mode?
    before = params[:before].to_s.to_i
    scope = scope.where(id: ...before) if before.positive?
    order = tab == "history" ? scope.in_order_of(:id, ids) : scope.order(id: :desc)
    rows = order.where(is_deleted: false).includes(:uploader, :upstream_mirror_post).limit(49).to_a
    visible = rows.first(48).select { |post| eligible_post?(post, CurrentUser.user) }
    preload_interactions(visible)
    authors = preload_author_payloads(visible, extra: [actor])
    preload_child_posts(visible)
    info = authors.fetch(actor.key)
    render json: {
      name: actor.name, about: info[:signature], own: own, site: info[:profile], user: info,
      works: visible.map do |post|
        { id: post.id, image: post.preview_file_url, url: catalog_post_path(post), video: post.is_video?,
          digg_count: post.display_up_score, comment_count: post.visible_comment_count(CurrentUser.user),
          item: douyin_item(post) }
      end,
      next: (p6_profile_path(actor.key, tab: tab, before: rows[47].id) if rows.size > 48 && tab != "history"),
    }
  end

  def connections
    actor = P6Author.find(params[:id])
    page = params[:page].to_i.clamp(1, 1000)
    authors = if params[:tab] == "followers"
      ids = TagSubscription.where(tag_id: actor.subscription_tags.map(&:id)).distinct.order(:user_id)
                           .offset((page - 1) * 30).limit(31).pluck(:user_id)
      users = User.where(id: ids).index_by(&:id)
      ids.filter_map { |id| P6Author.new(user: users[id]) if users[id] }
    elsif actor.user
      ids = TagSubscription.joins(:tag).where(user_id: actor.user.id, tags: { category: Tag.categories.artist })
                           .order(:tag_id).offset((page - 1) * 30).limit(31).pluck(:tag_id)
      tags = Tag.where(id: ids).index_by(&:id)
      ids.filter_map { |id| P6Author.new(tag: tags[id]) if tags[id] }
    else
      []
    end
    render json: { authors: authors.first(30).map { |author| author.json(CurrentUser.user, self) },
      next: ("/p6-feed/profiles/#{actor.key}/connections?tab=#{params[:tab] == "followers" ? "followers" : "following"}&page=#{page + 1}" if authors.size > 30) }
  end

  def author_recommendations
    actor = P6Author.find(params[:id])
    render json: { authors: actor.recommendations(CurrentUser.user).map { |author| author.json(CurrentUser.user, self) } }
  end

  def author
    redirect_to p6_path(profile: P6Author.find(params[:id]).key)
  end

  def me
    redirect_to p6_path(profile: CurrentUser.id)
  end

  def video
    redirect_to catalog_post_path(visible_post)
  end

  def search
    query = params[:q].to_s.strip.first(500)
    return redirect_to(posts_path(tags: query)) unless request.format.json?
    return render json: { items: [], next: nil } if query.blank?

    page = params[:page].to_i.clamp(1, 200)
    # 记录搜索历史必须每次真实发生，不能放在缓存里，否则重复搜索/刷新就丢掉历史。
    RecommendationSearch.record!(CurrentUser.user, query) if page == 1 && CurrentUser.user.is_logged_in?
    render json: Rails.cache.fetch(search_cache_key(query, page), expires_in: 12.seconds) { search_payload(query, page) }
  end

  # 搜索页是 P6 最重的接口：24 个作品，每个作品都要拼作者信息。12 秒的短缓存吸收
  # 重复提交、返回上一页、翻页回退这些请求；key 带 viewer 与 safe_mode，避免串号。
  def search_cache_key(query, page)
    ["p6-search-v2", query, page, CurrentUser.id, CurrentUser.safe_mode?]
  end

  def search_payload(query, page)
    # search_count: false 让 paginator 跳过总数查询（total_count 直接给 1_000_000）；
    # includes 让 24 条记录的 uploader / upstream_mirror_post 一次预加载，不再逐条回表。
    results = Post.tag_match(query).paginate(
      page, limit: 24, search_count: false, includes: [:uploader, :upstream_mirror_post]
    )
    visible = results.select { |post| eligible_post?(post, CurrentUser.user) }
    preload_interactions(visible)
    preload_author_payloads(visible)
    preload_child_posts(visible)
    {
      items: visible.map { |post| douyin_item(post) },
      next: (p6_search_path(q: query, page: page + 1, format: :json) if !results.is_last_page? && page < 200),
    }
  end

  def watch_video
    milliseconds = Integer(params[:milliseconds].to_s, exception: false)
    accepted = P6VideoView.record!(CurrentUser.user, visible_post, params[:token], milliseconds)
    head(accepted ? :no_content : :unprocessable_content)
  end

  def messages
    redirect_to dmails_path
  end

  def visit
    post = visible_post
    payload = RecommendationVisit.verifier.verified(params[:recommended].to_s.first(512), purpose: :p6_card)
    token = RecommendationVisit.token(CurrentUser.user, post) if payload == [CurrentUser.id, post.id]
    RecommendationVisit.record!(CurrentUser.user, post, token)
    render json: { token: RecommendationVisit.dwell_token(CurrentUser.user, post) }
  end

  def interaction_state
    post = visible_post
    actor = P6Author.for_post(post)
    render json: {
      isLoved: PostVote.exists?(user_id: CurrentUser.id, post_id: post.id, score: 1),
      isCollect: Favorite.exists?(user_id: CurrentUser.id, post_id: post.id),
      digg_count: post.display_up_score,
      collect_count: post.fav_count,
      author_uid: actor.key,
      isAttention: actor.following?(CurrentUser.user),
    }
  end

  def follow
    update_follow(P6Author.for_post(visible_post), params[:enabled].to_s == "true")
  end

  def follow_author
    update_follow(P6Author.find(params[:id]), params[:enabled].to_s == "true")
  end

  private

  def render_first_work
    user = CurrentUser.user
    ranked = if @channel == "recommended"
      RecommendationList.ids(session["p6_list_v4"]).presence || Rails.cache.read(p6_ranked_ids_key) || []
    else
      []
    end
    if @channel == "recommended"
      served = delivery_history.recent
      ranked -= served
      ranked = quick_recommendation_ids(user) - served if ranked.empty?
    end
    ids = ranked.first(8)
    candidates = Post.where(id: ids).in_order_of(:id, ids).includes(:uploader, :upstream_mirror_post)
    @posts = candidates.select { |post| eligible_post?(post, user) }
    if @posts.empty?
      @posts = ordered_feed("hot").where.not(id: Array(served).first(200)).limit(8).includes(:uploader, :upstream_mirror_post)
                                  .select { |post| eligible_post?(post, user) }
    end
    @posts = @posts.first(1)
    delivery_history.record(@posts) if @channel == "recommended"
    preload_interactions(@posts)
    preload_author_payloads(@posts, cached_stats_only: true)
    preload_child_posts(@posts)
    continuation = p6_feed_path(channel: @channel, page: 1, first_id: @posts.first&.id, view: "douyin")
    render json: { items: @posts.map { |post| douyin_item(post) }, next: continuation }
  rescue ActiveRecord::QueryCanceled
    # The subsequent request can still use the complete feed if this quick lookup times out.
    render json: { items: [], next: p6_feed_path(channel: @channel, page: 1, view: "douyin") }
  end

  def p6_ranked_ids_key
    ["p6-ranked-ids-v2", CurrentUser.id, CurrentSite.id, CurrentUser.safe_mode?, CurrentSite.required_tags]
  end

  def positive_first_id
    id = Integer(params[:first_id].to_s, exception: false)
    id if id&.between?(1, 9_223_372_036_854_775_807)
  end

  def quick_recommendation_ids(user)
    authors, topics = Rails.cache.read(preference_key) || [[], []]
    if authors.empty?
      authors = TagSubscription.joins(:tag).where(user_id: user.id, tags: { category: Tag.categories.artist }).limit(2).pluck("tags.name")
    end
    if topics.empty?
      favorites = Favorite.where(user_id: user.id).order(created_at: :desc).limit(3).pluck(:post_id)
      likes = PostVote.where(user_id: user.id, score: 1).order(id: :desc).limit(3).pluck(:post_id)
      names = Post.where(id: favorites | likes).pluck(:tag_string).flat_map(&:split).tally
      topics = names.select { |_, count| count > 1 }.sort_by { |name, count| [-count, name] }.first(2).map(&:first)
    end
    names = (authors.first(2) + topics.first(2)).select { |name| RecommendationProfile.literal_tag?(name) }.uniq
    return [] if names.empty?

    query = names.map { |name| "~#{name}" }.join(" ")
    ids = Post.tag_match("#{query} order:score", free_tags_count: names.size + 1).limit(24).ids
    seen = Favorite.where(user_id: user.id, post_id: ids).pluck(:post_id) |
           PostVote.where(user_id: user.id, post_id: ids).pluck(:post_id)
    ids - seen
  rescue OpenSearch::Transport::Transport::Error
    []
  end

  # Search index can be empty (e.g. after a rebuild); query the database directly.
  def ordered_feed(channel)
    scope = Post.where(is_deleted: false, file_ext: %w[jpg jpeg png gif webp avif webm mp4])
    scope = scope.where(rating: "s") if CurrentUser.safe_mode?
    channel == "hot" ? scope.order(hotness: :desc, id: :desc) : scope.order(created_at: :desc, id: :desc)
  end

  def database_feed(channel, page, first_id: nil)
    scope = ordered_feed(channel)
    scope = scope.where.not(id: first_id) if first_id
    rows = scope.offset((page - 1) * BATCH).limit(BATCH + 1).includes(:uploader, :upstream_mirror_post).to_a
    [rows.first(BATCH), rows.size > BATCH]
  end

  def preload_interactions(posts)
    ids = posts.map(&:id)
    @favorites = Favorite.where(user_id: CurrentUser.id, post_id: ids).pluck(:post_id).to_set
    @votes = PostVote.where(user_id: CurrentUser.id, post_id: ids, score: 1).pluck(:post_id).to_set
    @authors = P6Author.for_posts(posts)
  end

  def preload_author_payloads(posts, extra: [], cached_stats_only: false)
    actors = (@authors.values + extra).uniq(&:key)
    payloads = P6Author.payloads_for(actors, CurrentUser.user, self, cached_stats_only: cached_stats_only)
    @author_payloads = posts.to_h { |post| [post.id, payloads.fetch(@authors.fetch(post.id).key)] }
    payloads
  end

  # 组图作品会带出所有子图，逐条查询是 24 次往返；这里按 parent_id 一次取回。
  def preload_child_posts(posts)
    parents = posts.select(&:is_image?)
    @child_posts = if parents.empty?
      {}
    else
      Post.where(parent_id: parents.map(&:id)).includes(:upstream_mirror_post).order(:id).group_by(&:parent_id)
    end
  end

  def update_follow(actor, enabled)
    following = actor.follow!(CurrentUser.user, enabled)
    render json: { following: following, user: actor.json(CurrentUser.user, self) }
  rescue ArgumentError, ActiveRecord::RecordInvalid => error
    render json: { error: error.message }, status: :unprocessable_content
  end

  def douyin_item(post)
    uploader = post.uploader
    actor = @authors&.fetch(post.id, nil) || P6Author.for_post(post)
    # Collection endpoints serialize each author once per request.
    cached_author = @author_payloads&.fetch(post.id, nil)
    author_payload = cached_author || actor.json(CurrentUser.user, self)
    proof = RecommendationVisit.verifier.generate([CurrentUser.id, post.id], purpose: :p6_card, expires_in: 1.hour) if @channel == "recommended" && CurrentUser.user.is_logged_in?
    original = post.file_url
    sample = if post.is_video?
      post.sample_url.presence || original.presence || post.open_graph_video_url
    else
      post.sample_url
    end
    poster = post.preview_file_url
    desc = view_context.format_plaintext(post.description).to_s
    desc = "#{desc.first(500)}…" if desc.length > 500
    images = p6_images(post)
    {
      aweme_id: post.id.to_s, md5: post.md5, desc: desc, image: !post.is_video?,
      create_time: post.created_at.to_i, duration: post.duration.to_f,
      video: {
        poster: poster, cover: { url_list: [poster].compact }, duration: post.duration.to_f,
        play_addr: { url_list: [sample].compact },
        width: post.image_width.to_i, height: post.image_height.to_i,
      },
      quality: { sample: sample, original: original },
      images: images,
      image_count: images.length,
      music: {
        id: post.id.to_s, title: "@#{uploader.pretty_name}创作的原声", author: uploader.pretty_name,
        cover_thumb: { url_list: [poster].compact }, cover_medium: { url_list: [poster].compact },
        play_url: { url_list: [] },
      },
      author: author_payload,
      statistics: {
        digg_count: post.display_up_score, collect_count: post.fav_count,
        comment_count: post.visible_comment_count(CurrentUser.user), share_count: 0,
      },
      isLoved: @votes.include?(post.id), isCollect: @favorites.include?(post.id),
      # follow_status 与 following? 同源，命中作者缓存时不必再查一次 tag_subscriptions。
      isAttention: cached_author ? cached_author[:follow_status].to_i == 1 : actor.following?(CurrentUser.user),
      isOwn: uploader.id == CurrentUser.id,
      urls: {
        post: catalog_post_path(post), state: p6_interaction_state_path(post.id), annotations: p6_annotations_path(post.id), comments: p6_comments_path(post.id), visit: p6_visit_path(post.id), follow: p6_follow_path(post.id),
        vote: post_votes_path(post.id, format: :json), favorite: favorites_path(format: :json), unfavorite: favorite_path(post.id, format: :json),
      },
      proof: proof,
      watch: ({ url: p6_watch_video_path(post.id), token: P6VideoView.token(CurrentUser.user, post) } if post.is_video? && CurrentUser.user.is_logged_in?),
    }
  end

  # Image works expose the work itself plus every child work, parent first, children by id.
  def p6_images(post)
    return [] unless post.is_image?

    children = if @child_posts
      @child_posts[post.id] || []
    else
      post.children.includes(:upstream_mirror_post).to_a
    end
    ([post] + children).filter_map do |item|
      next unless eligible_post?(item, CurrentUser.user)

      url = p6_relative_url(item.large_file_url)
      next if url.blank?

      width, height = p6_image_dimensions(item)
      { url_list: [url], width: width, height: height, post_id: item.id, md5: item.md5, annotations_url: p6_annotations_path(item.id),
        quality: { sample: url, original: p6_relative_url(item.file_url) } }
    end
  end

  # Dimensions come from the stored attachment metadata (posts.image_*); legacy rows may only
  # have them on the upload, and mirrored rows fall back to the upstream file metadata.
  def p6_image_dimensions(post)
    width = post.image_width.to_i
    height = post.image_height.to_i
    if width <= 0 || height <= 0
      upload = post.upload
      if upload
        width = upload.image_width.to_i if width <= 0
        height = upload.image_height.to_i if height <= 0
      end
    end
    if (width <= 0 || height <= 0) && (mirror = post.upstream_mirror_post)
      width = mirror.upstream_data["width"].to_i if width <= 0
      height = mirror.upstream_data["height"].to_i if height <= 0
    end
    [width, height]
  end

  def p6_relative_url(url)
    return if url.blank?

    uri = URI.parse(url)
    uri.is_a?(URI::HTTP) ? uri.request_uri : url
  rescue URI::InvalidURIError
    url
  end

  def refresh_missing_comments(post)
    mirror = post.upstream_mirror_post
    return unless mirror&.upstream_state == "available" && mirror.archive_key.blank? &&
                  mirror.upstream_data["comment_count"].to_i.positive?
    return if mirror.upstream_comments.any? || post.comments.where.not(upstream_id: nil).exists?
    return unless mirror.native_post_id == post.id && mirror.md5 == post.md5

    Rails.cache.fetch(["p6-refresh-comments", mirror.id], expires_in: 45.seconds) do
      UpstreamMirror::CommunityCatalog.project("comments", parent_id: mirror.upstream_id, limit: 100)
      if UpstreamMirror::Client.enabled?
        UpstreamMirrorCommentsJob.perform_async(mirror.id)
        UpstreamMirrorCommentsJob.import_recent(mirror) unless post.comments.where.not(upstream_id: nil).exists?
      end
      true
    rescue UpstreamMirror::Client::Error, ActiveRecord::QueryCanceled
      true
    end
  end

  def upstream_comment_snapshots(post)
    snapshots = post.upstream_mirror_post&.upstream_comments || []
    return [] if snapshots.empty?

    imported = post.comments.where(upstream_id: snapshots.map { |comment| comment["id"] }).pluck(:upstream_id).to_set
    snapshots.filter_map do |entry|
      id = entry["id"].to_i
      next if id <= 0 || imported.include?(id) || entry["is_hidden"] || entry.dig("flags", "hidden")

      body = entry["body"].to_s
      author = entry["creator_name"].presence || (entry["creator"] if entry["creator"].is_a?(String)) || "上游用户"
      { id: "upstream-#{id}", author: author, body: body, html: view_context.format_text(body),
        date: entry["created_at"], score: entry["score"].to_i }
    end
  end

  def eligible_post?(post, user)
    (post.is_image? || post.is_video?) && super
  end

  def recommendation_profile(user)
    RecommendationProfile.for_feed(user, short_video: true)
  end

  def candidate_ids(profile)
    names = TagSubscription.joins(:tag).where(user_id: CurrentUser.id, tags: { category: Tag.categories.artist })
                           .limit(12).pluck("tags.name")
    super + names.flat_map { |name| Post.tag_match("#{name} order:created").limit(6).ids }
  end

  def visible_post
    post = Post.find(params[:id])
    raise ActiveRecord::RecordNotFound unless eligible_post?(post, CurrentUser.user)

    post
  end

  def follows
    SavedSearch.regular.where(user_id: CurrentUser.id)
  end

  def follow_key(id)
    "p6_author_#{id}"
  end
end
