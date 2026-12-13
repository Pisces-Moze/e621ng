# frozen_string_literal: true

class AvatarComponent < ViewComponent::Base
  include DeferredPosts
  with_collection_parameter :user

  def initialize(user:)
    super()
    @user = user
    @post_id = user&.avatar_id
    @upstream_avatar = UserAvatarUrlCache.get(user)&.last if user&.upstream_id && user.avatar_id.nil?

    deferred_post_ids.add(@post_id) if @post_id
  end

  def render?
    return false if user.blank?
    true
  end

  private

  attr_reader :user, :post_id

  def initial
    (user.pretty_name.strip.presence || "?").first.upcase
  end

  def article_attributes
    klass = %w[thumbnail avatar no-stats placeholder]
    klass.delete("placeholder") if @upstream_avatar || post_id.nil?

    {
      class: klass.join(" "),
      data: {
        "id": post_id,
        "initial": initial,
        "user-id": user.id,
        "user-hash": user.updated_at.to_i,
        "has-cropped-avatar": user.has_cropped_avatar?,
      },
    }
  end
end
