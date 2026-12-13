# frozen_string_literal: true

class UpstreamMirrorRemovalReasonsJob
  include Sidekiq::Job

  STREAM = "post_removal_reasons"
  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 10.minutes.to_i

  def perform(force = false)
    return unless UpstreamMirror::Client.enabled?

    settings = UpstreamMirrorSetting.current
    return unless settings.sync_due?(STREAM, force: force)

    state = settings.sync_progress.fetch(STREAM, {}).merge("last_attempt" => Time.current.utc.iso8601)
    due = UpstreamMirrorPost.where("account_scope = '' AND archive_key = '' AND upstream_state = 'deleted' AND md5 IS NOT NULL")
                            .where("native_post_id IS NOT NULL OR cached_at IS NOT NULL")
    if settings.sync_rescan_days(STREAM).positive?
      cutoff = settings.sync_rescan_days(STREAM).days.ago.utc.iso8601
      due = due.where("COALESCE(upstream_data #>> '{removal_review,checked_at}', '') < ?", cutoff)
    else
      due = due.where("upstream_data #>> '{removal_review,checked_at}' IS NULL")
    end
    client = UpstreamMirror::Client.new(background: true)
    due.order(Arel.sql("(cached_at IS NOT NULL) DESC"), upstream_id: :desc).limit(settings.sync_limit(STREAM)).each do |post|
      sync_reasons(post, client)
    end
    settings.update_sync_progress!(STREAM, state.merge("last_sync" => Time.current.utc.iso8601, "error" => nil))
  rescue UpstreamMirror::Client::Error => error
    settings.update_sync_progress!(STREAM, state.merge("error" => error.message))
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Upstream removal reasons deferred: #{error.class}")
    settings.update_sync_progress!(STREAM, state.merge("error" => "删除原因查询遇到数据库争用，将在下一轮重试。")) if state
  end

  private

  def sync_reasons(post, client)
    reasons = fetch_reasons(post, client)
    identity = post.media_identity_scope.where(upstream_state: "deleted")
    UpstreamMirrorPost.transaction do
      current = identity.lock.first
      next unless current

      review = current.upstream_data.fetch("removal_review", {}).merge("checked_at" => Time.current.utc.iso8601)
      review["reasons"] = reasons unless reasons.nil?
      current.update_columns(upstream_data: current.upstream_data.merge("removal_review" => review))
    end
  end

  def fetch_reasons(post, client)
    remote = client.post(post.upstream_id)
    return unless UpstreamMirrorPost.deleted_payload?(remote) && UpstreamMirrorPost.file_md5(remote) == post.md5

    created_at = parse_time(remote["created_at"])
    updated_at = parse_time(remote["updated_at"])
    return unless created_at && updated_at && created_at == parse_time(post.upstream_data["created_at"])

    client.post_flags(post.upstream_id).filter_map do |flag|
      next unless flag["is_deletion"] == true && flag["post_id"].to_i == post.upstream_id && flag["reason"].present?

      flagged_at = parse_time(flag["created_at"])
      next unless flagged_at && flagged_at.between?(created_at, updated_at)

      { "reason" => flag["reason"], "created_at" => flagged_at.utc.iso8601,
        "creator_id" => Integer(flag["creator_id"], exception: false) }
    end
  rescue UpstreamMirror::Client::Missing, UpstreamMirror::Client::Unauthorized
    nil
  end

  def parse_time(value)
    Time.iso8601(value) if value.is_a?(String)
  rescue ArgumentError
    nil
  end
end
