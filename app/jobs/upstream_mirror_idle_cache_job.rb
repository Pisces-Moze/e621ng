# frozen_string_literal: true

class UpstreamMirrorIdleCacheJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 30.minutes.to_i,
                  lock_args_method: ->(args) { [args.first] }

  def perform(slot, ids)
    return unless UpstreamMirror::Client.enabled?

    ids.each do |id, identity|
      settings = UpstreamMirrorSetting.current
      break if slot >= settings.idle_concurrency || !settings.idle_cache_allowed?

      UpstreamMirrorCacheJob.new.perform(id, identity)
    end
  end
end
