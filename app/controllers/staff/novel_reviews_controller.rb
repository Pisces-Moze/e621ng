# frozen_string_literal: true

module Staff
  class NovelReviewsController < ApplicationController
    before_action :novel_reviewer_only
    before_action :requires_reauthentication
    layout "mirror_admin"

    def index
      @novels = Novel.awaiting_review.includes(:author).order(:submitted_at)
                     .select(:id, :author_id, :submitted_at, Arel.sql("draft - 'body' - 'chapters' AS draft")).limit(100)
    end

    def show
      @novel = Novel.awaiting_review.find(params[:id])
    end

    def cover
      novel = Novel.awaiting_review.find(params[:id])
      image = novel.covers.find(novel.draft_cover_id)
      response.headers["X-Content-Type-Options"] = "nosniff"
      send_data image.data, type: image.content_type, disposition: "inline"
    end

    def update
      novel = Novel.find(params[:id])
      return head :unprocessable_content unless params[:decision].in?(%w[approve reject])

      novel.review!(CurrentUser.user, version: params[:lock_version], approve: params[:decision] == "approve",
                    note: params[:note].to_s.strip.first(2_000), content_rating: params[:content_rating])
      redirect_to staff_novel_reviews_path, notice: "已处理。", status: :see_other
    rescue Novel::EditConflict => error
      redirect_to(novel.review_status == "pending" ? staff_novel_review_path(novel) : staff_novel_reviews_path,
                  alert: error.message, status: :see_other)
    end

    private

    def novel_reviewer_only
      approver_only unless CurrentUser.is_admin?
    end
  end
end
