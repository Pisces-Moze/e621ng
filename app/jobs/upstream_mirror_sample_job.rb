# frozen_string_literal: true

class UpstreamMirrorSampleJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: 3, lock: :until_and_while_executing, lock_ttl: 15.minutes.to_i

  def perform(post_id, identity, rebuild = false)
    post = UpstreamMirrorPost.find_by(id: post_id)
    return unless post && post.media_identity == identity

    if post.restricted?
      settings = UpstreamMirrorSetting.current
      return unless settings.encrypted_credentials && settings.account_scope == post.account_scope
    end

    cache = UpstreamMirror::MediaCache.new(post)
    rebuild ? cache.prepare_samples! : cache.persist_samples!
  end
end
