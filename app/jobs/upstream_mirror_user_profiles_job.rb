# frozen_string_literal: true

class UpstreamMirrorUserProfilesJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: 8

  def perform
    return unless UpstreamMirror::Client.enabled?
    limit = UpstreamMirrorSetting.current.sync_limit("users")
    return if limit.zero?
    ids = Sidekiq.redis { |redis| redis.call("SPOP", "upstream_mirror:avatar-users", limit) }.map(&:to_i)
    return if ids.empty?
    records = UpstreamMirror::Client.new(background: true).users(ids).select { |entry| ids.include?(entry["id"].to_i) }
    UpstreamMirror::ShadowUsers.resolve(records, authoritative: true)
  rescue UpstreamMirror::Client::Error
    Sidekiq.redis { |redis| redis.call("SADD", "upstream_mirror:avatar-users", *ids) } if ids.present?
    raise
  ensure
    Sidekiq.redis do |redis|
      redis.call("DEL", "upstream_mirror:avatar-users-scheduled")
      if redis.call("SCARD", "upstream_mirror:avatar-users").positive? &&
         redis.call("SET", "upstream_mirror:avatar-users-scheduled", "1", "NX", "EX", 60)
        self.class.perform_in(UpstreamMirrorSetting.current.sync_interval("users").minutes)
      end
    end
  end
end
