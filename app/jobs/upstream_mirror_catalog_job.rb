# frozen_string_literal: true

class UpstreamMirrorCatalogJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: 2, lock: :until_and_while_executing, lock_ttl: 10.minutes.to_i

  def perform
    return unless UpstreamMirror::Client.enabled?

    schedule_media_retries if UpstreamMirror::Client.pause_remaining(:media).zero?
    UpstreamMirror::NativeCatalog.sync_tags
    pending = UpstreamMirrorPost.where("account_scope = '' AND NOT native_projected")
    UpstreamMirror::NativeCatalog.sync_posts(pending.order(id: :desc), limit: 400)
    oldest = pending.order(:id).limit(200).pluck(:id)
    if oldest.any?
      older = pending.where(id: oldest).order(Arel.sql("(cached_at IS NOT NULL) DESC"), :id)
      UpstreamMirror::NativeCatalog.sync_posts(older, limit: oldest.size)
    end
    UpstreamMirror::NativeCatalog.count_existing_tags(limit: 400)
    system_id = User.find_by(name: Danbooru.config.system_user)&.id
    if system_id
      old_uploads = UpstreamMirrorPost.joins(:native_post).where(posts: { uploader_id: system_id })
                                     .where("upstream_mirror_posts.uploader_id > 0")
                                     .where.not(upstream_state: "deleted")
      UpstreamMirror::NativeCatalog.sync_posts(old_uploads, limit: 100)
    end
  end

  private

  def schedule_media_retries
    settings = UpstreamMirrorSetting.current
    return unless settings.sync_due?("media_retry")

    stream = "media_retry"
    state = settings.sync_progress.fetch(stream, {}).merge("last_attempt" => Time.current.iso8601)
    scope = UpstreamMirrorPost.where("upstream_state = 'available' AND archive_key = ''")
    accounts = settings.encrypted_credentials ? ["", settings.account_scope] : [""]
    %w[media preview].each do |prefix|
      retry_at = "#{prefix}_retry_at"
      candidates = prefix == "preview" ? scope.or(UpstreamMirrorPost.where.not(cached_at: nil)) : scope
      candidates.where(account_scope: accounts, retry_at => ..Time.current)
                .order(retry_at).limit(settings.sync_limit(stream)).each do |post|
        UpstreamMirrorCacheJob.enqueue(post, prefix == "media" ? "original" : "preview")
      end
    end
    settings.update_sync_progress!(stream, state.merge("last_sync" => Time.current.iso8601, "error" => nil))
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Upstream media retry scheduling deferred: #{error.class}")
    settings.update_sync_progress!(stream, state.merge("error" => "媒体重试队列读取超时，将在下一轮重试。")) if state
  end
end
