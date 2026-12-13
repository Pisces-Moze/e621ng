# frozen_string_literal: true

class NovelInteractionsController < ApplicationController
  before_action :load_novel

  def reaction
    value = Integer(params[:value].to_s, exception: false)
    return head :unprocessable_content unless [-1, 0, 1].include?(value)
    return head :forbidden if @novel.author_id == CurrentUser.id

    set_engagement(reaction: value, reacted_at: (Time.current unless value.zero?))
    redirect_to reader_path("novel-feedback"), status: :see_other
  end

  def favorite
    set_engagement(favorited_at: (Time.current if request.put?))
    destination = params[:source] == "shelf" ? shelf_novels_path : reader_path("novel-feedback")
    redirect_to destination, status: :see_other
  end

  def create_comment
    raise APIThrottled if RateLimiter.throttle!("novel_comments:#{CurrentUser.id}", limit: 10, period: 1.minute)

    message = @novel.comments.build(user: CurrentUser.user, body: params[:body].to_s)
    if message.save
      redirect_to reader_path("novel-comment-#{message.id}"), notice: "评论已发布。", status: :see_other
    else
      redirect_to reader_path("novel-comments"), alert: "评论需要填写正文，最多 2,000 个字符。", status: :see_other
    end
  end

  def delete_comment
    comment = @novel.comments.find(params[:comment_id])
    return head :forbidden unless comment.user_id == CurrentUser.id || CurrentUser.is_moderator? || CurrentUser.is_admin?

    comment.destroy!
    redirect_to reader_path("novel-comments"), notice: "评论已删除。", status: :see_other
  end

  private

  def load_novel
    @novel = Novel.readable.find(params[:id])
  end

  def reader_path(anchor)
    chapter = params[:chapter].is_a?(String) && params[:chapter].present? ? params[:chapter] : 1
    read_novel_path(@novel, chapter: chapter, anchor: anchor)
  end

  def set_engagement(**attrs)
    NovelEngagement.upsert_all([attrs.merge(novel_id: @novel.id, user_id: CurrentUser.id)],
                              unique_by: %i[novel_id user_id], update_only: attrs.keys)
    NovelRecommendations.invalidate_profile(CurrentUser.id)
  end
end
