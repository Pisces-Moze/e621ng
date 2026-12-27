# frozen_string_literal: true

class UpstreamMirrorSampleBackfillJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 20.minutes.to_i

  STREAM = "sample_backfill"
  WINDOW = 20_000
  PAGE = 32

  def perform
    settings = UpstreamMirrorSetting.current
    return unless settings.object_store["enabled"] && settings.sync_due?(STREAM)

    state = settings.sync_progress.fetch(STREAM, {}).dup
    if state["completed_at"]
      return unless settings.sync_rescan_due?(STREAM, state["completed_at"])

      state = {}
    end
    storage = UpstreamMirror::Storage.new(settings)
    store = storage.object_store
    return unless store.enabled? && store.space[:available] > 2.megabytes

    state["last_attempt"] = Time.current.iso8601
    cursor = state["cursor"].to_i
    upper = cursor + WINDOW
    # Bound the primary-key scan even when millions of rows are uncached.
    rows = UpstreamMirrorPost.public_catalog.where.not(cached_at: nil)
      .where(id: (cursor + 1)..upper, file_ext: UpstreamMirror::MediaCache::SAMPLE_EXTENSIONS, file_size: 1..128.megabytes)
      .order(:id).limit(PAGE).preload(:native_post).to_a
    remaining = settings.sync_limit(STREAM)
    state.delete("error")
    rows.each do |post|
      break if remaining.zero? || !store.enabled?

      result = UpstreamMirror::MediaCache.new(post, storage: storage).prewarm_samples
      state["cursor"] = post.id
      state["checked"] = state["checked"].to_i + 1
      next unless result

      remaining -= 1
      if result == :uploaded
        state["uploaded"] = state["uploaded"].to_i + 1
      else
        state["error"] = "样图生成或上传失败，已安排单独重试。"
      end
    end
    if rows.size < PAGE && (rows.empty? || state["cursor"] == rows.last.id)
      state["cursor"] = upper
      state["completed_at"] = Time.current.iso8601 unless UpstreamMirrorPost.where("id > ?", upper).exists?
    end
    settings.update_sync_progress!(STREAM, state.merge("last_sync" => Time.current.iso8601))
  rescue ActiveRecord::StatementInvalid => error
    Rails.logger.warn("Mirror sample scan deferred: #{error.class}")
  end
end
