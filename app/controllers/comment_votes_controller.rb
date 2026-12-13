# frozen_string_literal: true

class CommentVotesController < ApplicationController
  include ConditionalSearchCount

  respond_to :json
  respond_to :html, only: [:index]
  before_action :member_only
  before_action :moderator_only, only: %i[index lock]
  before_action :admin_only, only: [:delete]
  before_action :ensure_lockdown_disabled
  skip_before_action :api_check

  def index
    # Only enable COUNT for searches that actually narrow results to avoid expensive queries
    search_params_for_count = search_count_params(
      narrowing: %i[id comment_id user_name user_id user_ip_addr],
    )

    @comment_votes = CommentVote
                     .includes(:user, comment: [:creator])
                     .search(search_params)
                     .paginate(params[:page], limit: params[:limit], search_count: search_params_for_count)

    if CurrentUser.is_staff? && request.format.html?
      ids = @comment_votes&.map(&:id)
      @latest = { params: request.query_parameters.merge("page" => "b#{ids[0] + 1}") } if ids.present?
    end

    respond_with(@comment_votes)
  end

  def create
    @comment = visible_comment
    @comment_vote = VoteManager.comment_vote!(comment: @comment, user: CurrentUser.user, score: params[:score])
    if @comment_vote == :need_unvote && !params[:no_unvote].to_s.truthy?
      VoteManager.comment_unvote!(comment: @comment, user: CurrentUser.user)
    end
    @comment.reload
    render json: { score: @comment.score, our_score: CommentVote.where(comment_id: @comment.id, user_id: CurrentUser.id).pick(:score).to_i }
  rescue UserVote::Error, ActiveRecord::RecordInvalid => e
    render_expected_error(422, e)
  end

  def destroy
    @comment = visible_comment
    VoteManager.comment_unvote!(comment: @comment, user: CurrentUser.user)
  rescue UserVote::Error => e
    render_expected_error(422, e)
  end

  def lock
    ids = params[:ids].split(",")

    ids.each do |id|
      VoteManager.comment_lock!(id)
    end
  end

  def delete
    ids = params[:ids].split(",")

    ids.each do |id|
      VoteManager.admin_comment_unvote!(id)
    end
  end

  private

  def visible_comment
    comment = Comment.find(params[:comment_id])
    post = comment.post
    raise ActiveRecord::RecordNotFound unless comment.is_accessible?(CurrentUser.user) &&
      (!post.is_comment_disabled? || CurrentUser.is_staff?) && post.visible? && Security::Lockdown.post_visible?(post, CurrentUser.user) &&
      (!CurrentUser.safe_mode? || post.rating == "s")
    comment
  end

  def search_params
    permitted_params = %i[comment_id user_name user_id comment_creator_id comment_creator_name timeframe score]
    permitted_params += %i[user_ip_addr duplicates_only order] if CurrentUser.is_admin?
    permit_search_params permitted_params
  end

  def ensure_lockdown_disabled
    render_expected_error(403, "Votes are disabled") if Security::Lockdown.votes_disabled? && !CurrentUser.is_staff?
  end
end
