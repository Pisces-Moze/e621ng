# frozen_string_literal: true

class UpstreamMirrorPost < ApplicationRecord
  belongs_to :native_post, class_name: "Post", optional: true
  scope :public_catalog, -> { where(account_scope: "") }
  scope :current_identity, -> { where(archive_key: "") }
  scope :archived, -> { where(upstream_state: %w[deleted unavailable]).where.not(cached_at: nil) }
  scope :pending_media, -> {
    where(upstream_state: "available", cached_at: nil).where.not(original_url: nil)
      .where("media_retry_at IS NULL OR media_retry_at <= ?", Time.current)
  }

  def self.ingest(records, account_scope: "", observed_at: Time.current)
    indexed = records.index_by { |data| Integer(data.fetch("id")) }
    indexed.each_slice(20).flat_map do |batch|
      ingest_batch(batch.to_h, account_scope: account_scope, observed_at: observed_at)
    end
  end

  def self.ingest_batch(indexed, account_scope:, observed_at:)
    transaction do
      rows = current_identity.where(upstream_id: indexed.keys, account_scope: account_scope)
      missing = indexed.keys - rows.pluck(:upstream_id)
      if missing.any?
        keys = missing.sort.map { |id| { upstream_id: id, account_scope: account_scope } }
        insert_all(keys, unique_by: :index_upstream_mirror_posts_on_public_identity)
      end
      posts = rows.order(:upstream_id).lock.index_by(&:upstream_id)
      indexed.map do |id, data|
        post = posts.fetch(id)
        if (post.checked_at.nil? || post.checked_at < observed_at) && !post.stale_payload?(data)
          post = post.fork_reused_identity!(data)
          post.apply_metadata!(data, observed_at)
        end
        post
      end
    end
  end

  private_class_method :ingest_batch

  def stale_payload?(data)
    incoming = self.class.file_md5(data)
    siblings = self.class.where(account_scope: account_scope, upstream_id: upstream_id).where.not(archive_key: "")
    return true if incoming && incoming != md5 && siblings.exists?(md5: incoming)
    return true if !incoming && siblings.exists?

    incoming_time = data["updated_at"]
    stored_time = upstream_data["updated_at"]
    incoming_time && stored_time && Time.iso8601(incoming_time) < Time.iso8601(stored_time)
  end

  def public_number
    return "#{upstream_id}-#{archive_key}" if archive_key.present?
    return "#{upstream_id}-#{available_archive_key}" if cached_at.present? && upstream_state.in?(%w[deleted unavailable])

    upstream_id.to_s
  end

  def fork_reused_identity!(data)
    incoming = self.class.file_md5(data)
    return self if md5.blank? || incoming.blank? || incoming == md5

    scope = self.class.where(account_scope: account_scope, upstream_id: upstream_id)
    update!(archive_key: available_archive_key, upstream_state: upstream_state == "deleted" ? "deleted" : "unavailable",
            native_projected: false)
    scope.create!(archive_key: "")
  end

  MEDIA_IDENTITY = %w[upstream_id account_scope archive_key md5 original_url preview_url].freeze

  def media_identity
    attributes.values_at(*MEDIA_IDENTITY)
  end

  def media_identity_scope
    self.class.where(id: id).where(MEDIA_IDENTITY.zip(media_identity).to_h)
  end

  def self.unambiguous_public_ids(ids)
    matches = public_catalog.where(upstream_id: ids)
    matches.current_identity.where.not(upstream_id: matches.where.not(archive_key: "").select(:upstream_id))
  end

  def self.reference_parents(entries)
    rows = public_catalog.where(upstream_id: entries.filter_map(&:parent_id).uniq)
                         .pluck(:upstream_id, :native_post_id, :upstream_data).group_by(&:first)
    entries.each_with_object({}) do |entry, parents|
      matches = rows.fetch(entry.parent_id, [])
      if matches.one?
        parents[entry.id] = matches.first[1]
      elsif matches.any? && entry.payload["created_at"].present?
        starts = matches.filter_map do |_, native_id, metadata|
          [Time.iso8601(metadata["created_at"]), native_id] if metadata["created_at"].present?
        end
        next unless starts.size == matches.size && starts.map(&:first).uniq.size == starts.size

        time = Time.iso8601(entry.payload.fetch("created_at"))
        parents[entry.id] = starts.select { |start, _| start <= time }.max_by(&:first)&.last
      end
    end
  end

  def self.retry_delay(attempts)
    [2**[attempts - 1, 9].min, 360].min.minutes
  end

  def available_archive_key
    if self.class.exists?(account_scope: account_scope, upstream_id: upstream_id, archive_key: "archive")
      "archive-#{id}"
    else
      "archive"
    end
  end

  def self.file_md5(data)
    value = (data["file"] || data.dig("files", "meta") || {})["md5"].to_s.downcase
    value if value.match?(/\A[a-f0-9]{32}\z/)
  end

  def self.deleted_payload?(data)
    data.dig("flags", "deleted") == true || data["is_deleted"] == true
  end

  def self.search_saved(query, before_id: nil)
    relation = where.not(upstream_state: nil)
      .where("upstream_state = ? OR cached_at IS NOT NULL", "available")
    relation = relation.where("upstream_id < ?", before_id) if before_id

    query.to_s.downcase.split.reduce(relation) do |results, term|
      case term
      when /\Arating:([seq])\z/
        results.where(rating: Regexp.last_match(1))
      when /\Aid:(\d+)\z/
        results.where(upstream_id: Regexp.last_match(1))
      when /\A-[^:*~?]+\z/
        results.where("NOT (tag_names @> ?::jsonb)", [term.delete_prefix("-")].to_json)
      when /\A[^:*~?]+\z/
        results.where("tag_names @> ?::jsonb", [term].to_json)
      else
        return none # Unsupported live query syntax must not broaden the local fallback.
      end
    end
  end

  def apply_metadata!(data, observed_at)
    deleted = self.class.deleted_payload?(data)
    files = data["files"] || {}
    file = data["file"] || files["meta"] || {}
    original = data["file"] || files["original"] || {}
    preview = data["preview"] || files["preview"] || {}
    md5 = self.class.file_md5(data)
    tags = data.fetch("tags", [])
    original_url = UpstreamMirror::Client.media_url(original["url"], md5: md5, original: true) if md5
    preview_url = UpstreamMirror::Client.media_url(preview["url"] || preview["jpg"] || preview["webp"], md5: md5) if md5
    new_file = !deleted && md5.present? && md5 != self.md5
    return if self.md5 && !md5 && !deleted

    assign_attributes(
      upstream_state: deleted ? "deleted" : "available",
      checked_at: observed_at
    )
    self.description = data["description"].to_s if data.key?("description") && (!deleted || data["description"].present?)
    self.rating = data["rating"] if data["rating"].present?
    if data.key?("tags") && (!deleted || tags.present?)
      self.tag_names = (tags.is_a?(Hash) ? tags.values.flatten : Array(tags)).uniq.sort
      self.artist_tags = tags.is_a?(Hash) ? tags.fetch("artist", []) : []
    end
    self.uploader_id = data["uploader_id"] if data["uploader_id"]
    self.uploader_name = data["uploader_name"] if data["uploader_name"]
    stats = data["stats"] || {}
    details = {
      "created_at" => data["created_at"], "updated_at" => data["updated_at"],
      "width" => original["width"] || file["width"], "height" => original["height"] || file["height"],
      "duration" => file["duration"], "sources" => data["sources"], "score" => stats["score"] || data["score"],
      "comment_count" => stats["comment_count"] || data["comment_count"],
      "fav_count" => stats["fav_count"] || stats["favorites"] || data["fav_count"], "hotness" => stats["hotness"],
      "approver_id" => data["approver_id"], "relationships" => data["relationships"], "pools" => data["pools"],
      "tag_categories" => (tags if tags.is_a?(Hash))
    }.compact
    anonymous_hidden = data.fetch("flags", {}).fetch("hide_from_anonymous", data["hide_from_anonymous"])
    if anonymous_hidden == true || anonymous_hidden == false
      details["hide_from_anonymous"] = anonymous_hidden
    elsif !restricted? && !deleted && md5.present? && original.key?("url")
      # Upstream's unauthenticated API nulls the URL when a file is hidden.
      details["upstream_guest_media_hidden"] = original["url"].blank?
    end
    self.upstream_data = upstream_data.merge(details)
    self.upstream_data = upstream_data.except("removal_review") unless deleted
    flags = %w[pending flagged deleted].to_h { |flag| [flag, data.fetch("flags", {}).fetch(flag, data["is_#{flag}"])] }
                                     .select { |_, value| value == true || value == false }
    self.upstream_data = upstream_data.merge("moderation" => upstream_data.fetch("moderation", {}).merge(flags))
    self.upstream_data = upstream_data.merge("approver_id" => data["approver_id"]) if data.key?("approver_id")
    unless deleted
      self.original_url = original_url if md5 && (new_file || original_url.present?)
      if md5
        extension = original_url ? File.extname(URI(original_url).path).delete_prefix(".") : file["ext"]
        self.md5 = md5
        self.file_size = file["size"] if new_file || file["size"].present?
        self.file_ext = extension if new_file || extension.present?
        self.preview_url = preview_url if new_file || preview_url.present? || preview_cached_at.nil?
      end
    end
    assign_attributes(cached_at: nil, preview_cached_at: nil, media_retry_at: nil, media_error: nil, media_attempts: 0) if new_file
    if will_save_change_to_original_url? || will_save_change_to_preview_url?
      assign_attributes(media_health: {}, media_checked_at: nil, media_check_at: nil, media_check_error: nil,
                        media_check_attempts: 0, preview_retry_at: nil, preview_error: nil, preview_attempts: 0)
    end
    if will_save_change_to_upstream_state?(to: "available")
      self.media_check_at = observed_at
    end
    self.native_projected = false if (changed & %w[upstream_data description tag_names rating md5 upstream_state original_url]).any?
    save!
  end

  def refresh!(client = UpstreamMirror::Client.new, verify_identity: false)
    return self if archive_key.present?

    observed_at = Time.current
    identity = media_identity_scope
    data = client.post(upstream_id)
    result = nil
    self.class.transaction do
      if (current = identity.lock.first)
        if verify_identity && !current.valid_status_payload?(data)
          Rails.logger.warn("Upstream status recheck received an unverified identity for mirror row #{id}")
          current.update_columns(checked_at: observed_at) if current.checked_at.nil? || current.checked_at < observed_at
        else
          result = self.class.ingest([data], account_scope: account_scope, observed_at: observed_at).first
        end
      end
    end
    result || reload
  rescue UpstreamMirror::Client::Missing
    due = identity.where("checked_at IS NULL OR checked_at <= ?", observed_at)
    due.where(upstream_state: "available")
       .update_all(upstream_state: "unavailable", checked_at: observed_at, native_projected: false)
    identity.where("checked_at IS NULL OR checked_at < ?", observed_at)
            .where(upstream_state: %w[unavailable deleted]).update_all(checked_at: observed_at)
    reload
  end

  def valid_status_payload?(data)
    return false unless Integer(data["id"], exception: false) == upstream_id

    incoming_md5 = self.class.file_md5(data)
    return false unless incoming_md5

    stored_at = upstream_data["created_at"]
    return incoming_md5 == md5 || md5.nil? if stored_at.blank?
    return false if data["created_at"].blank?

    stored_time = Time.iso8601(stored_at)
    incoming_time = Time.iso8601(data["created_at"])
    if md5.nil? || incoming_md5 == md5
      incoming_time == stored_time
    else
      !self.class.deleted_payload?(data) && incoming_time >= stored_time
    end
  rescue ArgumentError
    false
  end

  def upstream_display_status
    return :deleted if upstream_state == "deleted"
    return :unavailable unless upstream_state == "available"
    return :media_missing if media_health.dig("original", "state") == "missing"

    :available
  end

  def artists
    return artist_tags if artist_tags.any?

    UpstreamMirrorTag.where(name: tag_names, category: 1).order(:name).pluck(:name)
  end

  def hidden_from_guests?
    restricted? || upstream_data["hide_from_anonymous"] == true || upstream_data["upstream_guest_media_hidden"] == true
  end

  def restricted?
    account_scope.present?
  end
end
