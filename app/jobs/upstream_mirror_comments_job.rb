# frozen_string_literal: true

class UpstreamMirrorCommentsJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: 12, lock: :until_and_while_executing, lock_ttl: 15.minutes.to_i

  def self.import_recent(row)
    return false unless row.archive_key.blank? && row.md5.present? && row.native_post&.md5 == row.md5

    limit = UpstreamMirrorSetting.current.sync_limit("comments")
    return true if limit.zero?

    client = UpstreamMirror::Client.new
    verify_source!(row, client)
    results = client.comments(row.upstream_id, limit: limit)
    UpstreamCommunityEntry.ingest("comments", results.select { |comment| comment["post_id"].to_i == row.upstream_id })
    UpstreamMirror::CommunityCatalog.project("comments", parent_id: row.upstream_id, limit: limit)
    true
  end

  def self.verify_source!(row, client)
    data = client.post(row.upstream_id)
    source_time = row.upstream_data["created_at"]
    unless data["id"] == row.upstream_id && UpstreamMirrorPost.file_md5(data) == row.md5 &&
           (source_time.blank? || data["created_at"].present? && Time.iso8601(data["created_at"]) == Time.iso8601(source_time))
      raise UpstreamMirror::Client::Unavailable, "评论对应作品的编号、文件指纹或上传时间不一致。"
    end
  end

  def perform(id)
    row = UpstreamMirrorPost.public_catalog.find_by(id: id)
    return unless row && UpstreamMirror::Client.enabled?
    return unless row.archive_key.blank? && row.upstream_state == "available"
    return unless row.native_post&.md5 == row.md5
    limit = UpstreamMirrorSetting.current.sync_limit("comments")
    return if limit.zero?

    client = UpstreamMirror::Client.new(background: true)
    self.class.verify_source!(row, client)
    comments = {}
    page = nil
    loop do
      results = client.comments(row.upstream_id, page: page, limit: limit)
      return unless row.media_identity_scope.exists?

      UpstreamCommunityEntry.ingest("comments", results.select { |comment| comment["post_id"].to_i == row.upstream_id })
      results.each do |comment|
        next if comment["is_hidden"] || comment.dig("flags", "hidden")
        next if comment["post_id"].to_i != row.upstream_id

        comments[comment.fetch("id")] = comment.slice("id", "body", "creator_id", "creator_name", "creator", "created_at", "score")
      end
      break if results.size < limit

      cursor = "b#{results.map { |comment| Integer(comment.fetch("id")) }.min}"
      raise UpstreamMirror::Client::Unavailable, "上游评论分页没有推进。" if page == cursor
      page = cursor
    end
    row.media_identity_scope.update_all(upstream_comments: comments.values, comments_checked_at: Time.current)
    UpstreamMirror::CommunityCatalog.project("comments", parent_id: row.upstream_id, limit: comments.size + limit)
  rescue UpstreamMirror::Client::Missing
    row.media_identity_scope.update_all(comments_checked_at: Time.current)
  rescue UpstreamMirror::Client::Error => error
    if row
      row.media_identity_scope.update_all("upstream_data = jsonb_set(upstream_data, '{comments_error}', #{UpstreamMirrorPost.connection.quote(error.message.first(500).to_json)}::jsonb, true)")
    end
    raise
  end
end
