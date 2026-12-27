# frozen_string_literal: true

class UpstreamMirrorCommunityScheduleJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 15.minutes.to_i

  def perform(force = false)
    return unless UpstreamMirror::Client.enabled?

    streams = %w[help wiki_pages] + (UpstreamMirrorSetting::SYNC_STREAMS.keys - %w[posts tags help wiki_pages media_scan media_retry sample_backfill post_removal_reasons])
    streams.each do |kind|
      UpstreamMirrorCommunityJob.new.perform(kind, force)
    rescue ActiveRecord::Deadlocked => error
      Rails.logger.warn("Upstream stream #{kind} deferred: #{error.class}")
    end
  end
end
