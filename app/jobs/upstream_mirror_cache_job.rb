# frozen_string_literal: true

class UpstreamMirrorCacheJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: 2, lock: :until_and_while_executing, lock_ttl: 30.minutes.to_i

  def self.enqueue(post, kind = nil)
    perform_async(post.id, post.media_identity, kind)
  end

  def perform(post_id, identity = nil, kind = nil)
    post = UpstreamMirrorPost.find_by(id: post_id)
    return unless post && identity == post.media_identity && UpstreamMirror::Client.enabled?
    if post.restricted?
      settings = UpstreamMirrorSetting.current
      return unless settings.encrypted_credentials && settings.account_scope == post.account_scope
    end

    cache = UpstreamMirror::MediaCache.new(post)
    kinds = kind ? [kind.to_sym] : %i[original preview]
    kinds.each { |type| cache.cache_media!(type) }
  end
end
