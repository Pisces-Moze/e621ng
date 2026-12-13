# frozen_string_literal: true

class UpstreamMirrorNotesBatchJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: 12

  sidekiq_retry_in do |count, _error, _job|
    [UpstreamMirrorPost.retry_delay(count + 1).to_i, UpstreamMirror::Client.pause_remaining(:api)].max
  end

  class SnapshotClient
    def initialize(posts, notes)
      @posts, @notes = posts, notes
    end

    def post(id)
      @posts.fetch(id) { raise UpstreamMirror::Client::Unavailable, "上游未返回对应作品，保留现有图注并重试。" }
    end

    def notes(id, page: nil, limit: 100)
      rows = @notes.fetch(id, [])
      rows = rows.select { |note| note.fetch("id") < page.delete_prefix("b").to_i } if page
      rows.first(limit)
    end
  end

  def self.enqueue(rows)
    return if rows.empty? || !UpstreamMirror::Client.enabled?
    return if UpstreamMirrorSetting.current.sync_limit("notes").zero?
    rows.each_slice(100) do |batch|
      identities = batch.map { |row| [row.id, row.md5, row.native_post_id, row.upstream_data["created_at"]] }
      perform_async(identities)
    end
  end

  def perform(identities)
    return unless UpstreamMirror::Client.enabled?
    settings = UpstreamMirrorSetting.current
    limit = settings.sync_limit("notes")
    return if limit.zero?
    rows = identities.filter_map do |id, md5, native_id, created_at|
      row = UpstreamMirrorPost.public_catalog.current_identity.find_by(id: id, md5: md5, native_post_id: native_id)
      next unless row && row.upstream_data["created_at"] == created_at
      state = row.upstream_data.fetch("annotations", {})
      next if state["checked_at"].present? && Time.iso8601(state["checked_at"]) > settings.sync_interval("notes").minutes.ago
      row if UpstreamMirror::PostNotes.eligible?(row)
    end
    return if rows.empty?
    client = UpstreamMirror::Client.new(background: true)
    ids = rows.map(&:upstream_id)
    posts = client.posts(tags: "status:any id:#{ids.join(',')}", limit: ids.size).index_by { |post| post.fetch("id") }
    notes, page = [], nil
    loop do
      batch = client.notes_for_posts(ids, page: page, limit: limit)
      raise UpstreamMirror::Client::Unavailable, "批量图注返回了其他作品。" unless batch.all? { |note| ids.include?(note["post_id"]) }
      notes.concat(batch)
      break if batch.size < limit
      cursor = "b#{batch.map { |note| Integer(note.fetch("id")) }.min}"
      raise UpstreamMirror::Client::Unavailable, "批量图注分页未推进。" if page && cursor.delete_prefix("b").to_i >= page.delete_prefix("b").to_i
      page = cursor
    end
    snapshot = SnapshotClient.new(posts, notes.uniq { |note| note.fetch("id") }.sort_by { |note| -note.fetch("id") }.group_by { |note| note.fetch("post_id") })
    rows.each do |row|
      UpstreamMirror::PostNotes.sync!(row, client: snapshot)
    rescue UpstreamMirror::Client::Error, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
      Rails.logger.warn("Upstream note audit deferred for mirror row #{row.id}: #{error.class}")
      UpstreamMirrorNotesJob.perform_in(UpstreamMirrorPost.retry_delay(1), row.id, row.md5,
        row.native_post_id, row.upstream_data["created_at"])
    end
  end
end
