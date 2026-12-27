# frozen_string_literal: true

class UpstreamMirrorSampleJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: 3, lock: :until_and_while_executing, lock_ttl: 15.minutes.to_i

  def perform(post_id, identity)
    post = UpstreamMirrorPost.find_by(id: post_id)
    return unless post && post.media_identity == identity

    UpstreamMirror::MediaCache.new(post).persist_samples!
  end
end
