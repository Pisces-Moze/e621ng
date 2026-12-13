# frozen_string_literal: true

class NovelsController < ApplicationController
  SORTS = {
    "latest" => "默认 · 最新发布", "rating" => "评分", "hot" => "热议",
    "favorites" => "收藏", "reads" => "阅读量", "comments" => "评论数", "oldest" => "最早发布",
  }.freeze
  RANKS = {
    "rating" => "ranks.average DESC NULLS LAST, ranks.votes DESC NULLS LAST",
    "favorites" => "COALESCE(ranks.favorites, 0) DESC",
    "reads" => "COALESCE(ranks.readers, 0) DESC",
    "comments" => "COALESCE(comment_ranks.total, 0) DESC",
    "hot" => "COALESCE(ranks.recent_activity, 0) + COALESCE(comment_ranks.recent, 0) * 4 DESC",
  }.freeze

  skip_before_action :require_site_account, only: %i[index show read cover]
  before_action -> { require_site_account(public_read: true) }, only: %i[index show read cover]
  before_action :admin_only, only: :approve
  before_action :requires_reauthentication, only: :approve
  before_action :load_owned_novel, only: %i[edit update destroy draft_cover]
  before_action :load_filters, only: %i[index recommendations]
  before_action :load_browse_tags, only: %i[index recommendations]

  def index
    @sort = SORTS.key?(params[:sort]) ? params[:sort] : "latest"
    if CurrentUser.user.is_logged_out?
      @login_hidden_count = novel_scope(Novel.published_at_visible_ratings.where(guest_readable: false)).count
    end
    scope = novel_scope.summaries.includes(:author)
    scope = ranked(scope)
    page = params[:page].to_s.to_i.clamp(1, 1_000)
    @previous_page = page - 1 if page > 1
    @novels = scope.order(id: :desc).offset((page - 1) * 24).limit(25).to_a
    @next_page = page + 1 if @novels.size > 24
    @novels = @novels.first(24)
    @stats = NovelEngagement.stats(@novels.map(&:id))
  end

  def recommendations
    no_store
    user = CurrentUser.user
    requested_batch = params[:batch].to_s
    continuing = /\A[0-9a-f]{24}\z/.match?(requested_batch)
    @recommendation_batch = continuing ? requested_batch : SecureRandom.hex(12)
    recommender = NovelRecommendations.new(user)
    impressions = NovelRecommendationImpression.where(user: user)
    shown = impressions.where(created_at: 1.day.ago..).select(:novel_id)
    current_ids = impressions.where(batch: @recommendation_batch).order(:position).pluck(:novel_id)
    scope = novel_scope
    if current_ids.any?
      @novels = recommender.eligible(scope).summaries.includes(:author).in_order_of(:id, current_ids).to_a
      @stats = NovelEngagement.stats(@novels.map(&:id))
    else
      candidates = continuing ? scope.where.not(id: shown) : scope
      @novels = recommender.results(scope: candidates, limit: 24, seed: @recommendation_batch)
      @stats = recommender.stats
      NovelRecommendationImpression.record_batch!(user, @recommendation_batch, @novels) if recommendation_navigation?
    end
    available = recommender.eligible(scope).where.not(id: shown).where.not(id: @novels.map(&:id))
    @next_recommendation_batch = SecureRandom.hex(12) if available.exists?
  end

  def mine
    owned = Novel.where(author_id: CurrentUser.id)
    @writer_tab = params[:tab].to_s.presence_in(%w[works data comments]) || "overview"
    @writer_page = params[:page].to_s.to_i.clamp(1, 1_000)
    if @writer_tab == "comments"
      @writer_comments = NovelComment.where(novel_id: owned.select(:id)).joins(:novel).includes(:user)
                                     .select("novel_comments.*", Arel.sql("NULLIF(novels.published_data->>'title', '') AS work_title"))
                                     .order("novel_comments.id DESC")
                                     .offset((@writer_page - 1) * 24).limit(25).to_a
      return
    end

    if @writer_tab == "overview"
      @status_counts = owned.group(:review_status).count
      @published_count = owned.published.count
    end
    @status = params[:status].to_s.presence_in(Novel::STATUS.keys) if @writer_tab == "works"
    @title_query = params[:q].to_s.strip.first(100) if @writer_tab == "works"
    scope = @writer_tab == "data" ? owned.published : owned
    scope = scope.where(review_status: @status) if @status
    if @title_query.present?
      key = "%#{Novel.sanitize_sql_like(@title_query)}%"
      scope = scope.where("draft->>'title' ILIKE ? OR published_data->>'title' ILIKE ?", key, key)
    end
    @novels = scope.select(:id, :review_status, :published_at, :updated_at, :review_note, :lock_version,
                            :published_cover_id, :draft_cover_id,
                            Arel.sql("published_data->>'title' AS published_title"),
                            Arel.sql("draft - 'body' - 'chapters' AS draft"))
                   .order(updated_at: :desc, id: :desc).offset((@writer_page - 1) * 24).limit(25).to_a
    @more_works = @novels.size > 24
    @novels = @novels.first(24)
    if @writer_tab == "data"
      ids = @novels.map(&:id)
      @writer_stats = NovelEngagement.stats(ids)
      @writer_favorites = NovelEngagement.where(novel_id: ids).where.not(favorited_at: nil).group(:novel_id).count
      @writer_comment_counts = NovelComment.where(novel_id: ids).group(:novel_id).count
      @chart = NovelEngagement.daily_series(ids, days: 14)
    end
  end

  def writer_zone
    @novels = Novel.where(author_id: CurrentUser.id)
                   .select(:id, :review_status, :published_at, :updated_at, :review_note, :lock_version,
                           :published_cover_id, :draft_cover_id,
                           Arel.sql("published_data->>'title' AS published_title"),
                           Arel.sql("draft - 'body' - 'chapters' AS draft"))
                   .order(updated_at: :desc).limit(5).to_a
    @status_counts = Novel.where(author_id: CurrentUser.id).group(:review_status).count
  end

  def shelf
    @shelf_sort = params[:sort] == "added" ? "added" : "read"
    order = @shelf_sort == "added" ? "novel_engagements.favorited_at DESC" : "novel_engagements.read_at DESC NULLS LAST"
    @novels = Novel.readable.summaries.includes(:author)
                   .joins("INNER JOIN novel_engagements ON novel_engagements.novel_id = novels.id")
                   .where(novel_engagements: { user_id: CurrentUser.id })
                   .where.not(novel_engagements: { favorited_at: nil })
                   .order(Arel.sql(order)).limit(60).to_a

    ids = @novels.map(&:id)
    @stats = NovelEngagement.stats(ids)
    chapter_ids = Novel.where(id: ids).pluck(:id, :published_data).to_h do |id, data|
      [id, NovelManuscript.from(data).map { |chapter| chapter["id"] }]
    end
    @progress = NovelEngagement.where(user_id: CurrentUser.id, novel_id: ids)
                               .pluck(:novel_id, :chapters_read)
                               .to_h { |id, read| [id, read.reverse.find { |chapter| chapter_ids.fetch(id).include?(chapter) }] }
    @chapter_ids = chapter_ids
  end

  def favorites
    redirect_to shelf_novels_path(sort: "added"), status: :moved_permanently
  end

  def create
    novel = Novel.create!(author: CurrentUser.user)
    respond_to do |format|
      format.json { render json: { url: edit_novel_path(novel) } }
      format.html { redirect_to edit_novel_path(novel), status: :see_other }
    end
  end

  def approve
    @novel = Novel.where(author_id: CurrentUser.id, review_status: "pending").find(params[:id])
    @novel.review!(CurrentUser.user, version: params[:lock_version], approve: true,
                   note: "", content_rating: @novel.draft_rating)
    redirect_to novel_path(@novel), notice: "已审核通过。", status: :see_other
  rescue Novel::EditConflict => error
    redirect_to edit_novel_path(@novel), alert: error.message, status: :see_other
  end

  def edit
  end

  def preview
    load_owned_novel
    return head :unprocessable_content if request.raw_post.bytesize > 512.kilobytes

    payload = JSON.parse(request.raw_post)
    return head :unprocessable_content unless payload.is_a?(Hash)

    chapters = payload["chapters"]
    return head :unprocessable_content unless chapters.is_a?(Array)

    normalized = NovelManuscript.parse(JSON.generate(chapters))
    render json: {
      synopsis_html: NovelMarkdown.render_markdown(payload["synopsis"].to_s),
      chapters: normalized.map do |chapter|
        { id: chapter["id"], title: chapter["title"], html: NovelMarkdown.render_chapter(chapter) }
      end,
    }
  rescue JSON::ParserError, NovelManuscript::Invalid
    head :unprocessable_content
  end

  def autosave_beacon
    load_owned_novel
    return head :conflict if @novel.review_status == "pending"

    raw = params[:novel]
    return head :unprocessable_content unless raw.is_a?(String) && raw.bytesize <= NovelManuscript::MAX_JSON + 64.kilobytes

    data = JSON.parse(raw)
    return head :unprocessable_content unless data.is_a?(Hash)

    fields = data.slice(*Novel::EDITOR_FIELDS, "chapters_json", "lock_version").transform_values(&:to_s)
    version = fields.delete("lock_version")
    chapters_json = fields.delete("chapters_json")
    @novel.save_draft!(fields, version: version, upload: nil, submit: false, chapters_json: chapters_json)
    head :no_content
  rescue Novel::EditConflict
    head :conflict
  rescue JSON::ParserError, ActiveRecord::RecordInvalid
    head :unprocessable_content
  end

  def update
    fields = params.require(:novel).permit(*Novel::EDITOR_FIELDS, :chapters_json, :cover, :lock_version, :remove_cover)
    data = fields.slice(*Novel::EDITOR_FIELDS).to_h.transform_values(&:to_s)
    @novel.save_draft!(data, version: fields[:lock_version], upload: fields[:cover], submit: params[:submit] == "review",
                       chapters_json: fields[:chapters_json], remove_cover: fields[:remove_cover] == "1")
    if request.format.json?
      render json: { version: @novel.lock_version, words: NovelManuscript.word_count(NovelManuscript.from(@novel.draft)) }
    else
      redirect_to edit_novel_path(@novel), notice: (@novel.review_status == "pending" ? "已送审。" : "已保存。"), status: :see_other
    end
  rescue ActiveRecord::RecordInvalid => error
    message = error.record.errors.full_messages.to_sentence
    @novel.reload
    unless request.format.json?
      @novel.draft = @novel.draft.merge(data.except("guest_readable"))
      @submitted_chapters = fields[:chapters_json]
    end
    edit_error(message, :unprocessable_content)
  rescue Novel::EditConflict => error
    if request.format.json?
      @novel.reload
      render json: {
        error: error.message,
        conflict: true,
        current_version: @novel.lock_version,
        server: novel_form_payload(@novel),
      }, status: :conflict
    else
      edit_error(error.message, :conflict)
    end
  end

  def destroy
    title = @novel.with_lock do
      next if @novel.review_status == "pending"

      name = @novel.title
      @novel.soft_delete!
      name
    end
    unless title
      respond_to do |format|
        format.json { render json: { error: "稿件正在审核中，审核结束后才能删除。" }, status: :unprocessable_content }
        format.html { redirect_to mine_novels_path(tab: "works"), alert: "稿件正在审核中，审核结束后才能删除。", status: :see_other }
      end
      return
    end

    respond_to do |format|
      format.json { render json: { deleted: true, title: title } }
      format.html { redirect_to mine_novels_path(tab: "works"), notice: "已删除《#{title}》。", status: :see_other }
    end
  end

  def show
    @novel = Novel.readable.find(params[:id])
    token = params[:from_recommendation]
    @recommendation_token = track_recommendation_click(token)
    if params[:chapter].present?
      return redirect_to read_novel_path(@novel, chapter: params[:chapter], from_recommendation: @recommendation_token,
                                        comments_before: params[:comments_before], anchor: params[:jump])
    end

    @chapters = NovelManuscript.from(@novel.published_data)
    @synopsis_html = NovelMarkdown.render_synopsis(@novel.published_data)
    @stats = NovelEngagement.stats([@novel.id]).fetch(@novel.id, [0, 0, nil])
    @favorites_count = NovelEngagement.where(novel: @novel).where.not(favorited_at: nil).count
    @comment_count = @novel.comments.count
    @related = NovelRecommendations.related(@novel)

    engagement = NovelEngagement.find_by(novel: @novel, user: CurrentUser.user)
    chapter_ids = @chapters.map { |entry| entry["id"] }
    last_read_id = engagement&.chapters_read&.reverse&.find { |id| chapter_ids.include?(id) }
    if last_read_id
      index = @chapters.index { |entry| entry["id"] == last_read_id }
      @progress_chapter = index && index + 1
    end
  end

  def read
    @novel = Novel.readable.find(params[:id])
    @chapters = NovelManuscript.from(@novel.published_data)
    chapter = params.fetch(:chapter, "1").to_s
    index = if /\A\d+\z/.match?(chapter)
      chapter.to_i
    else
      found = @chapters.index { |entry| entry["id"] == chapter }
      found && found + 1
    end
    raise ActiveRecord::RecordNotFound unless index&.between?(1, @chapters.size)

    @chapter = index
    section = @chapters.fetch(@chapter - 1)
    @section_title = section.fetch("title")
    @section_html = NovelMarkdown.render_chapter(section)
    @chapter_id = section.fetch("id")

    if CurrentUser.user.is_logged_in? && recommendation_navigation? && @novel.author_id != CurrentUser.id
      token = track_recommendation_click(params[:from_recommendation])
      NovelEngagement.read!(@novel, CurrentUser.user, token, chapter_id: @chapter_id)
    end
    @stats = NovelEngagement.stats([@novel.id]).fetch(@novel.id, [0, 0, nil])
    @engagement = NovelEngagement.find_by(novel: @novel, user: CurrentUser.user)
    @rating = @engagement&.rating
    @reactions = NovelEngagement.where(novel: @novel).where.not(reaction: 0).group(:reaction).count
    @favorites_count = NovelEngagement.where(novel: @novel).where.not(favorited_at: nil).count
    @comments = @novel.comments.order(id: :desc).includes(:user).limit(26)
    before_id = params[:comments_before].to_s.to_i
    @comments = @comments.where("id < ?", before_id) if before_id.positive?
    @comments = @comments.to_a
  end

  def rate
    novel = Novel.readable.find(params[:id])
    rating = Integer(params[:rating].to_s, exception: false)
    return head :unprocessable_content unless rating&.between?(1, 5)
    return head :forbidden if novel.author_id == CurrentUser.id

    NovelEngagement.upsert_all([{ novel_id: novel.id, user_id: CurrentUser.id, rating: rating, rated_at: Time.current }],
                              unique_by: %i[novel_id user_id], update_only: %i[rating rated_at])
    NovelRecommendations.invalidate_profile(CurrentUser.id)
    redirect_to read_novel_path(novel, chapter: params[:chapter].presence || 1), status: :see_other
  end

  def cover
    novel = Novel.readable.select(:id, :published_cover_id).find(params[:id])
    send_cover(novel, novel.published_cover_id)
  end

  def draft_cover
    send_cover(@novel, @novel.draft_cover_id)
  end

  private

  def recommendation_navigation?
    request.get? && request.format.html? && request.headers["Sec-Purpose"].to_s.exclude?("prefetch") &&
      request.headers["Purpose"] != "prefetch" && request.headers["X-Gallery-Prefetch"] != "1"
  end

  def track_recommendation_click(token)
    payload = NovelEngagement.recommendation_payload(@novel, CurrentUser.user, token)
    return unless payload

    NovelRecommendationImpression.click!(CurrentUser.user, payload[2], @novel) if recommendation_navigation?
    token
  end

  def load_browse_tags
    @browse_tags = NovelTag.joins(:novel_taggings).where(novel_taggings: { novel_id: Novel.readable.select(:id) })
                          .group(:id).order(Arel.sql("COUNT(*) DESC"), :name, :category).limit(24).to_a
  end

  def load_filters
    @content_rating = Novel.available_ratings.key?(params[:rating]) ? params[:rating] : nil
    @query = params[:q].to_s.strip.first(100)
    @active_category = params[:category].presence_in(Novel::TAG_CATEGORIES.keys)
    @active_tag = NovelTag.normalize_name(params[:tag]) if params[:tag].is_a?(String) && params[:tag].present?
  end

  def novel_scope(scope = Novel.readable)
    scope = scope.where(published_rating: @content_rating) if @content_rating
    if @active_tag
      tags = NovelTag.where(name: @active_tag)
      tags = tags.where(category: @active_category) if @active_category
      scope = scope.where(id: NovelTagging.where(novel_tag: tags).select(:novel_id))
    end
    if @query.present?
      query = "%#{Novel.sanitize_sql_like(@query)}%"
      scope = scope.where("published_data->>'title' ILIKE :query OR published_data->>'synopsis' ILIKE :query", query: query)
    end
    scope
  end

  def ranked(scope)
    if %w[rating favorites reads hot].include?(@sort)
      scope = scope.joins(<<~SQL.squish)
        LEFT JOIN (
          SELECT novel_id, COUNT(read_at) AS readers, COUNT(rating) AS votes, AVG(rating) AS average,
            COUNT(favorited_at) AS favorites,
            COUNT(*) FILTER (WHERE read_at >= CURRENT_TIMESTAMP - INTERVAL '7 days') +
              3 * COUNT(*) FILTER (WHERE favorited_at >= CURRENT_TIMESTAMP - INTERVAL '7 days') +
              2 * COUNT(*) FILTER (WHERE reaction = 1 AND reacted_at >= CURRENT_TIMESTAMP - INTERVAL '7 days') +
              COUNT(*) FILTER (WHERE rated_at >= CURRENT_TIMESTAMP - INTERVAL '7 days') AS recent_activity
          FROM novel_engagements GROUP BY novel_id
        ) ranks ON ranks.novel_id = novels.id
      SQL
    end
    if %w[hot comments].include?(@sort)
      scope = scope.joins(<<~SQL.squish)
        LEFT JOIN (
          SELECT novel_id, COUNT(*) AS total,
            COUNT(*) FILTER (WHERE created_at >= CURRENT_TIMESTAMP - INTERVAL '7 days') AS recent
          FROM novel_comments GROUP BY novel_id
        ) comment_ranks ON comment_ranks.novel_id = novels.id
      SQL
    end
    rank = RANKS[@sort]
    scope = scope.order(Arel.sql(rank)) if rank
    scope.order(published_at: @sort == "oldest" ? :asc : :desc)
  end

  def load_owned_novel
    @novel = Novel.where(author_id: CurrentUser.id).find(params[:id])
  end

  def novel_form_payload(novel)
    fields = novel.draft.slice(*Novel::LIMITS.keys).to_h.transform_values(&:to_s)
    fields["guest_readable"] = novel.guest_readable? ? "1" : "0"
    fields["chapters_json"] = NovelManuscript.from(novel.draft).to_json
    fields
  end

  def edit_error(message, status)
    if request.format.json?
      render json: { error: message }, status: status
    else
      @edit_error = message
      render :edit, status: status
    end
  end

  def send_cover(novel, id)
    cover = novel.covers.find(id)
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data cover.data, type: cover.content_type, disposition: "inline"
  end
end
