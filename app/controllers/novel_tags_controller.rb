# frozen_string_literal: true

class NovelTagsController < ApplicationController
  before_action :admin_only, only: %i[edit update]
  before_action :requires_reauthentication, only: %i[edit update]

  def index
    scope = NovelTag.all
    @category = params[:category] if Novel::TAG_CATEGORIES.key?(params[:category])
    @query = NovelTag.normalize_name(params[:q]).first(160)
    scope = scope.where(category: @category) if @category
    scope = scope.where("name LIKE ?", "%#{NovelTag.sanitize_sql_like(@query)}%") if @query.present?

    counts = NovelTagging.where(novel_id: Novel.readable.select(:id)).group(:novel_tag_id)
                         .select(:novel_tag_id, Arel.sql("COUNT(*) AS novel_count"))
    scope = scope.joins("LEFT JOIN (#{counts.to_sql}) novel_counts ON novel_counts.novel_tag_id = novel_tags.id")
    scope = scope.where.not(novel_counts: { novel_count: nil }) if Novel.available_ratings.size == 1
    scope = scope.order(Arel.sql("COALESCE(novel_counts.novel_count, 0) DESC")) if request.format.json?
    @page = params[:page].to_s.to_i.clamp(1, 1_000)
    @tags = scope.select("novel_tags.*, COALESCE(novel_counts.novel_count, 0) AS novel_count")
                 .order(:category, :name).offset((@page - 1) * 50).limit(51).to_a
    @next_page = @page + 1 if @tags.size > 50
    @tags = @tags.first(50)
    respond_to do |format|
      format.html
      format.json { render json: @tags.map { |tag| { name: tag.name, category: tag.category } } }
    end
  end

  def edit
    @tag = NovelTag.find(params[:id])
  end

  def update
    @tag = NovelTag.find(params[:id])
    if @tag.update(params.require(:novel_tag).permit(:description))
      redirect_to novel_tags_path(category: @tag.category), notice: "标签说明已保存。", status: :see_other
    else
      render :edit, status: :unprocessable_content
    end
  end
end
