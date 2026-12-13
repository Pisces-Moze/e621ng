# frozen_string_literal: true

class UpstreamMirrorPostStatusJob
  include Sidekiq::Job

  STREAM = "post_status_recheck"
  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 10.minutes.to_i

  def perform(force = false)
    return unless UpstreamMirror::Client.enabled?

    settings = UpstreamMirrorSetting.current
    return unless settings.sync_due?(STREAM, force: force)
    return if UpstreamMirror::Client.pause_remaining(:api).positive?

    observed_at = Time.current
    state = settings.sync_progress.fetch(STREAM, {}).merge("last_attempt" => observed_at.iso8601)
    accounts = [""]
    accounts << settings.account_scope if settings.encrypted_credentials
    due = UpstreamMirrorPost.where(account_scope: accounts)
      .where("archive_key = '' AND upstream_state IN ('unavailable', 'deleted') AND (native_post_id IS NOT NULL OR cached_at IS NOT NULL)")
    unless force
      days = settings.sync_rescan_days(STREAM)
      due = days.zero? ? due.where(checked_at: nil) :
        due.where("checked_at IS NULL OR checked_at <= ?", observed_at - days.days)
    end
    due = due.order(Arel.sql("checked_at ASC NULLS FIRST"), :id)
    limit = settings.sync_limit(STREAM)
    candidates = due.where(upstream_state: "unavailable").limit(limit).to_a
    candidates += due.where(upstream_state: "deleted").limit(limit - candidates.size).to_a if candidates.size < limit

    public_client = UpstreamMirror::Client.new(background: true)
    restricted_client = UpstreamMirror::Client.new(credentials: settings.credentials, background: true) if settings.encrypted_credentials
    candidates.each do |post|
      post.refresh!(post.restricted? ? restricted_client : public_client, verify_identity: true)
    rescue UpstreamMirror::Client::Unauthorized => error
      Rails.logger.warn("Upstream status recheck deferred for mirror row #{post.id}: #{error.class}")
      post.media_identity_scope.where(upstream_state: post.upstream_state)
          .where("checked_at IS NULL OR checked_at < ?", observed_at).update_all(checked_at: observed_at)
    end
    settings.update_sync_progress!(STREAM, state.merge("last_sync" => Time.current.iso8601, "error" => nil))
  rescue UpstreamMirror::Client::Error => error
    settings.update_sync_progress!(STREAM, state.merge("error" => error.message)) if state
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Upstream status recheck deferred: #{error.class}")
    settings.update_sync_progress!(STREAM, state.merge("error" => "作品状态复查遇到数据库争用，将在下一轮重试。")) if state
  end
end
