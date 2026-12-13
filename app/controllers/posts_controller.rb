# frozen_string_literal: true

class PostsController < ApplicationController
  include JsonResponseHelper

  skip_before_action :require_site_account, only: %i[index show show_seq random count]
  before_action -> { require_site_account(public_read: true) }, only: %i[index show show_seq random count]

  before_action :member_only, except: %i[show show_seq index random count]
  before_action :admin_only, only: [:update_iqdb]
  before_action :ensure_lockdown_disabled, except: %i[index show show_seq random count]
  respond_to :html, :json

  def index
    params[:md5] = nil unless params[:md5].is_a?(String)
    if params[:md5].present?
      @post = Post.find_by!(md5: params[:md5])
      enforce_post_access!(@post)
      respond_with(@post) do |format|
        format.html { redirect_to catalog_post_path(@post) }
        format.json do
          pick_json_format(@post, mode: params[:mode], collection: false, public_ids: public_post_response?)
        end
      end
    else
      @tag_query = tag_query
      unless @tag_query.is_a?(String)
        @tag_query = ""
        render_expected_error(400, "Invalid tags parameter")
        return
      end

      unless prefetch_request?
        UpstreamMirrorSetting.record_mirror_visit! if UpstreamMirror::Client.enabled? && request.format.html?
        refresh_native_catalog
      end
      native_query = catalog_search_query(@tag_query, default_creation_order: !params[:page].to_s.match?(/\A[ab]\d+\z/))
      @browse_order = "created" if !@tag_query.match?(/(?:\A|\s)order:/i) && native_query.end_with?("order:created")
      @search_title = @tag_query.split.first(25).join(" ").tr("_", " ").presence

      @post_set = PostSets::Post.new(native_query, params[:page], limit: params[:limit], random: params[:random])
      @posts = @post_set.posts

      # Record trending tags for page 1 queries to avoid double-counting pagination
      if !prefetch_request? && @tag_query.present? && (params[:page].blank? || params[:page].to_i <= 1)
        SearchTrendHourly.record_query!(@tag_query, ip: request.remote_ip)
      end
      if @tag_query.present? && (params[:page].blank? || params[:page] == "1")
        record_recommendation_signal { RecommendationSearch.record!(CurrentUser.user, @tag_query) }
      end

      @query = @tag_query.blank? ? [] : @tag_query.strip.split(/ /, 2).compact_blank
      if @query.length == 1 && !CurrentUser.safe_mode?
        @wiki_page = WikiPage.titled(@query[0])

        # redirect?
        if @wiki_page.present? && @wiki_page.parent.present?
          @wiki_page = WikiPage.titled(@wiki_page.parent)
        end

        @wiki_text = @wiki_page.present? ? @wiki_page.body : ""
        if @wiki_text.present?
          @wiki_text = @wiki_text
                       .gsub(/thumb #\d+ ?/, "")
                       .strip
                       .truncate(512)
        end
      end

      respond_with(@posts) do |format|
        format.json do
          pick_json_format(@post_set.api_posts.select { |post| post.visible? && Security::Lockdown.post_visible?(post, CurrentUser.user) }, mode: params[:mode], public_ids: public_post_response?)
        end
        format.atom
      end
    end
  end

  def count
    query = tag_query
    unless query.is_a?(String)
      render_expected_error(400, "Invalid tags parameter", format: :json)
      return
    end

    max_count = (Danbooru.config.max_numbered_pages * Danbooru.config.max_per_page) + 1
    search = Post.tag_match(query)
    total = search.count_only(max_count: max_count)
    render json: { count: total, capped: search.count_capped? }
  end

  def show
    request.format = :html if request.format.to_s == "*/*"
    @post = public_post_response? ? find_catalog_post(params[:id]) : Post.find(params[:id].to_s.delete_prefix("internal-"))

    enforce_post_access!(@post)
    prepare_mirrored_post
    if request.format.html? && params[:id].to_s != @post.catalog_key.to_s
      return redirect_to post_path(@post.catalog_key, request.query_parameters)
    end
    prepare_recommendation_visit(params[:from_recommendation])
    prepare_recommendation_sequence(params[:rec_list])

    # Parse params
    @current_set_id = params[:post_set_id].to_i if params[:post_set_id].is_a?(String)
    @current_pool_id = params[:pool_id].to_i if params[:pool_id].is_a?(String)

    include_deleted = @post.is_deleted? || (@post.parent_id.present? && @post.parent.is_deleted?) || CurrentUser.is_approver?
    @parent_post_set = PostSets::PostRelationship.new(@post.parent_id, include_deleted: include_deleted, want_parent: true)
    @children_post_set = PostSets::PostRelationship.new(@post.id, include_deleted: include_deleted, want_parent: false)

    @has_samples = @post.is_image? || @post.video_sample_list[:has]

    if request.format.html? && (@post.comment_count > 0 || @post.upstream_mirror_post)
      @comments = @post.comments.above_threshold.includes(:creator, :updater).to_a
      Comment.preload_vote_by!(@comments, CurrentUser.id) unless CurrentUser.user&.is_logged_out?
    else
      @comments = Comment.none
    end

    respond_with(@post) do |format|
      format.json do
        pick_json_format(@post, mode: params[:mode], collection: false, public_ids: public_post_response?)
      end
    end
  end

  def show_seq
    query = params[:q].presence || params[:tags].presence || ""
    return head :bad_request unless query.is_a?(String)

    native_query = catalog_search_query(query, default_creation_order: params[:browse_order] == "created")
    context = PostSearchContext.new(params, query: native_query)
    @post = context.post
    params[:browse_page] = context.browse_page if context.browse_page

    enforce_post_access!(@post)
    prepare_mirrored_post
    @has_samples = @post.is_image? || @post.video_sample_list[:has]
    prepare_recommendation_visit(nil)

    # Parse params
    params[:post_set_id] = params[:post_set_id].is_a?(String) ? params[:post_set_id].to_i : nil
    params[:pool_id] = params[:pool_id].is_a?(String) ? params[:pool_id].to_i : nil

    include_deleted = @post.is_deleted? || (@post.parent_id.present? && @post.parent.is_deleted?) || CurrentUser.is_approver?
    @parent_post_set = PostSets::PostRelationship.new(@post.parent_id, include_deleted: include_deleted, want_parent: true)
    @children_post_set = PostSets::PostRelationship.new(@post.id, include_deleted: include_deleted, want_parent: false)

    if request.format.html? && (@post.comment_count > 0 || @post.upstream_mirror_post)
      @comments = @post.comments.above_threshold.includes(:creator, :updater).to_a
      Comment.preload_vote_by!(@comments, CurrentUser.id) unless CurrentUser.user&.is_logged_out?
    else
      @comments = Comment.none
    end

    @fixup_post_url = true

    respond_with(@post) do |format|
      format.html { render "posts/show" }
      format.json do
        pick_json_format(@post, mode: params[:mode], collection: false)
      end
    end
  end

  def update
    @post = Post.find(params[:id])
    ensure_can_edit(@post)

    pparams = post_params
    pparams.delete(:tag_string) if pparams[:tag_string_diff].present?
    pparams.delete(:source) if pparams[:source_diff].present?
    @post.update(pparams)
    respond_with_post_after_update(@post)
  end

  def revert
    @post = Post.find(params[:id])
    ensure_can_edit(@post)
    @version = @post.versions.find(params[:version_id])

    @post.revert_to!(@version)

    respond_with(@post, &:js)
  end

  def copy_notes
    @post = Post.find(params[:id])
    ensure_can_edit(@post)
    @other_post = Post.find(params[:other_post_id].to_i)
    @post.copy_notes_to(@other_post)

    if @post.errors.any?
      @error_message = @post.errors.full_messages.join("; ")
      render json: { success: false, reason: @error_message }.to_json, status: 400
    else
      head 204
    end
  end

  def random
    tags = params[:tags] || ""
    @post = Post.tag_match("#{tags} order:random").limit(1).first
    raise ActiveRecord::RecordNotFound if @post.nil?
    enforce_post_access!(@post)
    respond_with(@post) do |format|
      format.html { redirect_to catalog_post_path(@post, q: params[:tags]) }
      format.json do
        pick_json_format(@post, mode: params[:mode], collection: false)
      end
    end
  end

  def mark_as_translated
    @post = Post.find(params[:id])
    ensure_can_edit(@post)
    @post.mark_as_translated(params[:post])
    respond_with_post_after_update(@post)
  end

  def update_iqdb
    @post = Post.find(params[:id])
    @post.update_iqdb_async
    respond_with_post_after_update(@post)
  end

  private

  def enforce_post_access!(post)
    return if !post.loginblocked? && !post.safeblocked? && !post.siteblocked? && Security::Lockdown.post_visible?(post, CurrentUser.user) &&
      (!CurrentUser.user.is_logged_out? || post.visible?)

    raise ActiveRecord::RecordNotFound
  end

  def public_post_response?
    request.format.html? || (request.format.json? && !params[:mode].to_s.in?(%w[thumbnail thumbnails]) &&
      !params[:id].to_s.start_with?("internal-"))
  end

  def find_catalog_post(key)
    posts = Post.includes(:uploader, :approver, :upstream_mirror_post)
    if (match = /\Ainternal-(\d+)\z/.match(key.to_s))
      return posts.find(match[1])
    end
    match = /\A(\d+)(?:-(archive(?:-\d+)?))?\z/.match(key.to_s)
    raise ActiveRecord::RecordNotFound unless match

    id, archive_key = match.captures
    row = catalog_row(id, archive_key)
    return posts.find(row.native_post_id) if row&.native_post_id
    raise ActiveRecord::RecordNotFound if archive_key

    if UpstreamMirror::Client.enabled? && row.nil?
      row = UpstreamMirrorPost.ingest([UpstreamMirror::Client.new.post(id)]).first
    end
    if row
      UpstreamMirror::NativeCatalog.sync_posts(UpstreamMirrorPost.where(id: row.id), limit: 1)
      return posts.find(row.reload.native_post_id) if row.native_post_id
    end

    posts.find(id)
  rescue UpstreamMirror::Client::Error
    posts.find(id)
  end

  def catalog_row(id, archive_key)
    mirror = UpstreamMirrorPost.public_catalog.where(upstream_id: id)
    return mirror.current_identity.first unless archive_key

    mirror.find_by(archive_key: archive_key) || mirror.archived.current_identity.first&.then do |row|
      row if row.available_archive_key == archive_key
    end
  end

  def catalog_search_query(query, default_creation_order:)
    native_query = public_post_response? ? resolve_catalog_ids(query) : query
    if default_creation_order && UpstreamMirror::Client.enabled? && !native_query.match?(/(?:\A|\s)order:/i)
      native_query = [native_query, "order:created"].reject(&:blank?).join(" ")
    end
    native_query
  end

  def resolve_catalog_ids(query)
    query.gsub(/(?<!\S)id:(\d+)(?:-(archive(?:-\d+)?))?(?!\S)/) do |token|
      id, key = Regexp.last_match.captures
      native_id = catalog_row(id, key)&.native_post_id
      native_id ? "id:#{native_id}" : token
    end
  end

  def refresh_native_catalog
    return unless UpstreamMirror::Client.enabled? && params[:page].to_s.in?(["", "1"])
    return unless @tag_query.split.all? { |term| !term.include?(":") || term.match?(/\A(?:rating:[seq]|order:(?:hot|score|created|id_desc))\z/i) }

    query = CurrentUser.safe_mode? ? [@tag_query, "rating:s"].join(" ").strip : @tag_query
    key = ActiveSupport::Digest.hexdigest(query)
    cache_key = ["upstream-mirror-native-search-refresh", key]
    return unless Rails.cache.write(cache_key, "queued", expires_in: 35.seconds, unless_exist: true)

    jid = UpstreamMirrorSearchRefreshJob.perform_async(query)
    Rails.cache.delete(cache_key) unless jid
  rescue UpstreamMirror::Client::Error, PostIndex::ImportError => error
    Rails.logger.info("Upstream catalog refresh deferred: #{error.class}")
  end

  def prepare_mirrored_post
    row = @post.upstream_mirror_post
    UpstreamMirror::PostNotes.repair_marker!(@post) if row
    UpstreamMirror::PostNotes.request(@post) if row && request.format.html? && !prefetch_request?
    return unless row && request.format.html? && UpstreamMirror::Client.enabled?

    UpstreamMirrorSetting.record_mirror_visit!
    UpstreamMirror::NativeCatalog.count_existing_tags(relation: UpstreamMirrorPost.where(id: row.id), limit: 1) if row.native_counted_tags.nil?
    if row.upstream_state == "available" &&
       (row.upstream_data["width"].blank? || row.checked_at.nil? || row.checked_at < 5.minutes.ago)
      begin
        row = row.refresh!
        unless row.native_projected?
          UpstreamMirror::NativeCatalog.sync_posts(UpstreamMirrorPost.where(id: row.id), limit: 1)
          @post.reload
          enforce_post_access!(@post)
        end
      rescue UpstreamMirror::Client::Error => error
        Rails.logger.info("Upstream preview metadata refresh deferred for mirror row #{row.id}: #{error.class}")
      rescue PostIndex::ImportError
        # Comments and downloads can proceed independently of metadata refresh.
      end
    end
    UpstreamMirrorCacheJob.enqueue(row) if row.cached_at.nil? && row.upstream_state == "available"
    if row.upstream_state == "available" && row.archive_key.blank? &&
       (row.comments_checked_at.nil? || row.comments_checked_at < 15.minutes.ago)
      UpstreamMirrorCommentsJob.perform_async(row.id)
      if row.comments_checked_at.nil? && row.upstream_data["comment_count"].to_i.positive? &&
         !@post.comments.where.not(upstream_id: nil).exists?
        Rails.cache.fetch(["mirror-recent-comments", row.id], expires_in: 2.minutes) do
          UpstreamMirrorCommentsJob.import_recent(row)
        end
      end
    end
    Rails.cache.fetch(["mirror-tag-categories", row.id], expires_in: 30.minutes) do
      UpstreamMirror::NativeCatalog.hydrate_tag_categories(row.tag_names)
      true
    end
  rescue UpstreamMirror::Client::Error, PostIndex::ImportError
    # Native pages keep their persisted copy when upstream access is interrupted.
  end

  def tag_query
    return params[:tags] if params[:tags].present?
    return "" unless params[:post].is_a?(ActionController::Parameters)
    params[:post][:tags].presence || ""
  end

  # 推荐页冻结列表：按该次推荐的顺序解析上一张 / 下一张
  def prepare_recommendation_sequence(token)
    return if token.blank?

    ids = RecommendationList.ids(token)
    position = ids.index(@post.id)
    return unless position

    prev_id = position.positive? ? ids[position - 1] : nil
    next_id = ids[position + 1]
    @recommendation_sequence = {
      token: token,
      position: position + 1,
      total: ids.size,
      prev_id: prev_id,
      next_id: next_id,
      page: (position / RecommendationsController::PAGE_SIZE) + 1,
      # 只为生成曝光令牌，不需要真实记录
      prev_token: prev_id && RecommendationVisit.token(CurrentUser.user, Post.new(id: prev_id)),
      next_token: next_id && RecommendationVisit.token(CurrentUser.user, Post.new(id: next_id)),
    }
  end

  def prepare_recommendation_visit(token)
    return unless @post.visible? && !@post.is_deleted?

    record_recommendation_signal do
      RecommendationVisit.record!(CurrentUser.user, @post, token)
      @recommendation_dwell_token = RecommendationVisit.dwell_token(CurrentUser.user, @post)
    end
  end

  def record_recommendation_signal
    return unless request.get? && request.format.html? && CurrentUser.user.is_logged_in?
    return if prefetch_request?

    yield
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Recommendation signal deferred: #{error.class}")
  end

  def prefetch_request?
    request.headers["Sec-Purpose"].to_s.include?("prefetch") || request.headers["Purpose"] == "prefetch" ||
      request.headers["X-Gallery-Prefetch"] == "1"
  end

  def respond_with_post_after_update(post)
    respond_with(post) do |format| # rubocop:disable Metrics/BlockLength
      format.html do # rubocop:disable Metrics/BlockLength
        if post.warnings.any?
          warnings = post.warnings.full_messages.join(".\n \n")
          if warnings.length > 45_000
            Dmail.create_automated({
              to_id: CurrentUser.id,
              title: "Post update notices for post ##{post.id}",
              body: "While editing post ##{post.id} some notices were generated. Please review them below:\n\n#{warnings[0..45_000]}",
            })
            flash[:notice] = "What the heck did you even do to this poor post? That generated way too many warnings. But you get a dmail with most of them anyways"
          elsif warnings.length > 1500
            Dmail.create_automated({
              to_id: CurrentUser.id,
              title: "Post update notices for post ##{post.id}",
              body: "While editing post ##{post.id} some notices were generated. Please review them below:\n\n#{warnings}",
            })
            flash[:notice] = "This edit created a LOT of notices. They have been dmailed to you. Please review them"
          else
            flash[:notice] = warnings
          end
        end

        if post.errors.any?
          @message = post.errors.full_messages.join("; ")
          if flash[:notice].present?
            flash[:notice] += "\n\n#{@message}"
          else
            flash[:notice] = @message
          end
        end
        response_params = { q: params[:tags_query], pool_id: params[:pool_id], post_set_id: params[:post_set_id] }
        response_params.compact_blank!
        redirect_to catalog_post_path(post, response_params)
      end

      format.json do
        pick_json_format(post, mode: params[:mode], collection: false)
      end
    end
  end

  def ensure_can_edit(post)
    raise User::PrivilegeError, "镜像作品的标签与描述由 e621 同步。" if post.upstream_mirror_post

    can_edit = CurrentUser.can_post_edit_with_reason
    raise User::PrivilegeError, "Updater #{User.throttle_reason(can_edit)}" unless can_edit == true
  end

  def ensure_lockdown_disabled
    access_denied if Security::Lockdown.uploads_disabled? && !CurrentUser.is_staff?
  end

  def post_params
    permitted_params = %i[
      tag_string old_tag_string
      tag_string_diff source_diff
      parent_id old_parent_id
      source old_source
      description old_description
      rating old_rating
      edit_reason
    ]
    permitted_params += %i[is_rating_locked] if CurrentUser.is_privileged?
    permitted_params += %i[is_note_locked bg_color] if CurrentUser.is_staff?
    permitted_params += %i[is_comment_locked] if CurrentUser.is_moderator?
    permitted_params += %i[is_status_locked is_comment_disabled locked_tags hide_from_anonymous hide_from_search_engines hide_favorites_list] if CurrentUser.is_admin?

    params.require(:post).permit(permitted_params)
  end
end
