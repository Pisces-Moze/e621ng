# frozen_string_literal: true

class UpstreamMirrorSearchRefreshJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: 2, lock: :until_and_while_executing, lock_ttl: 10.minutes.to_i

  def perform(query)
    return unless UpstreamMirror::Client.enabled?

    observed_at = Time.current
    rows = UpstreamMirrorPost.ingest(
      UpstreamMirror::Client.new(background: true).posts(tags: query.presence, limit: 40),
      observed_at: observed_at
    )
    pending = UpstreamMirrorPost.where(id: rows.map(&:id), native_projected: false)
    UpstreamMirror::NativeCatalog.sync_posts(pending, limit: 40, refresh: true)
  end
end
