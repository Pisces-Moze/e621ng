# frozen_string_literal: true

class UpstreamMirrorMediaScanJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 10.minutes.to_i

  def perform(force = false)
    return unless UpstreamMirror::Client.enabled?

    settings = UpstreamMirrorSetting.current
    return unless settings.sync_due?("media_scan", force: force)
    return if UpstreamMirror::Client.pause_remaining(:media).positive?

    client = UpstreamMirror::Client.new(background: true)
    state = settings.sync_progress.fetch("media_scan", {}).merge("last_attempt" => Time.current.iso8601)
    scope = UpstreamMirrorPost.public_catalog
    if settings.encrypted_credentials
      scope = UpstreamMirrorPost.where(account_scope: ["", settings.account_scope])
    end
    due = scope.current_identity.where(upstream_state: "available").where.not(md5: nil)
               .where("original_url IS NOT NULL OR preview_url IS NOT NULL")
    unless force
      due = due.where("media_check_at IS NULL OR media_check_at <= ?", Time.current)
    end
    errors = due.order(Arel.sql("media_check_at ASC NULLS LAST"), :id).limit(settings.sync_limit("media_scan")).filter_map do |post|
      probe = post.restricted? ? UpstreamMirror::Client.new(credentials: settings.credentials, background: true) : client
      scan(post, probe, settings)
    end
    state["last_sync"] = Time.current.iso8601 if errors.empty?
    settings.update_sync_progress!("media_scan", state.merge("error" => errors.first))
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Upstream media scan deferred: #{error.class}")
    settings.update_sync_progress!("media_scan", state.merge("error" => "媒体巡检遇到数据库争用，将在下一轮重试。")) if state
  end

  private

  def scan(post, client, settings)
    identity = post.media_identity_scope
    writable = UpstreamMirrorPost.where(id: identity.lock("FOR NO KEY UPDATE SKIP LOCKED").select(:id))
    cache = UpstreamMirror::MediaCache.new(post)
    health = post.media_health.dup
    %i[original preview].each do |kind|
      next unless cache.source(kind)

      health[kind.to_s] = begin
        client.probe_media(cache.source(kind), preview: kind == :preview, expected_type: cache.source_type(kind))
        { "state" => "available" }
      rescue UpstreamMirror::Client::Missing => error
        { "state" => "missing", "reason" => error.message }
      end
      health[kind.to_s]["checked_at"] = Time.current.iso8601
    end
    missing = health.values.any? { |item| item["state"] == "missing" }
    interval = [settings.sync_rescan_days("media_scan"), 1].max.days
    updated = writable.update_all(
      media_health: health, media_checked_at: Time.current, media_check_at: (missing ? 6.hours : interval).from_now,
      media_check_error: health.values.filter_map { |item| item["reason"] }.first, media_check_attempts: 0
    )
    return if updated.zero?

    post.refresh!(client) if missing
    if health.dig("preview", "state") == "missing"
      post.reload
      UpstreamMirrorCacheJob.enqueue(post) if identity.exists? && (post.cached_at || health.dig("original", "state") == "available")
    end
    nil
  rescue UpstreamMirror::Client::Error => error
    attempt = post.media_check_attempts + 1
    delay = [UpstreamMirrorPost.retry_delay(attempt).to_i, UpstreamMirror::Client.pause_remaining(:media),
             UpstreamMirror::Client.pause_remaining(:api)].max
    writable.update_all(
      media_health: health, media_check_error: error.message, media_check_attempts: attempt,
      media_check_at: delay.seconds.from_now
    )
    error.message
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Upstream media scan deferred for mirror row #{post.id}: #{error.class}")
    "部分媒体巡检遇到数据库争用，将在下一轮重试。"
  end
end
