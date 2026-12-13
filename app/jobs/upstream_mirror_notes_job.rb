# frozen_string_literal: true

class UpstreamMirrorNotesJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: 12, lock: :until_and_while_executing, lock_ttl: 15.minutes.to_i

  # Sidekiq's retry set retains the retry even while this job holds its unique
  # execution lock; perform_in from inside that lock may be deduplicated away.
  sidekiq_retry_in do |count, error, job|
    if error.is_a?(UpstreamMirror::Client::Paused)
      [UpstreamMirror::Client.pause_remaining(:api), 12].max
    else
      UpstreamMirrorPost.retry_delay(count + 1).to_i
    end
  end

  def perform(id, md5, native_id, created_at)
    row = UpstreamMirrorPost.public_catalog.find_by(id: id)
    return unless row && row.md5 == md5 && row.native_post_id == native_id && row.upstream_data["created_at"] == created_at

    UpstreamMirror::PostNotes.sync!(row)
  rescue UpstreamMirror::Client::Error, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    raise unless row

    attempts = row.upstream_data.dig("annotations", "attempts").to_i + 1
    delay = UpstreamMirrorPost.retry_delay(attempts).to_i
    delay = [UpstreamMirror::Client.pause_remaining(:api), 12].max if error.is_a?(UpstreamMirror::Client::Paused)
    reason = error.is_a?(UpstreamMirror::Client::Error) ? error.message : "数据库暂忙，图注将在下一轮重试。"
    UpstreamMirror::PostNotes.write_state!(row, "md5" => md5, "native_post_id" => native_id,
      "attempts" => attempts, "error" => reason.first(500), "retry_at" => (Time.current + delay).iso8601)
    raise
  ensure
    Sidekiq.redis { |redis| redis.call("DEL", UpstreamMirror::PostNotes.queue_key(row)) } if row
  end
end
