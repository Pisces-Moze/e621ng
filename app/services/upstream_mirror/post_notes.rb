# frozen_string_literal: true

module UpstreamMirror
  module PostNotes
    module_function

    # These cursors cover the whole local catalog, independent of page visits.
    # Work imported after its note feed was fetched is picked up on the next sweep.
    def project_pending!(state, limit:)
      cursor = state["projection_cursor"]
      next_cursor = ReferenceCatalog.project("notes", limit: limit, after_upstream_id: cursor)
      if next_cursor.nil?
        state["projection_cycle_at"] = Time.current.iso8601
        next_cursor = ReferenceCatalog.project("notes", limit: limit) if cursor
      end
      state["projection_cursor"] = next_cursor
    end

    def maintain!(state, limit:)
      project_pending!(state, limit: limit * 3)
      notes = Note.where(id: (state["marker_cursor"].to_i + 1)..).order(:id).limit(limit * 3)
                  .pluck(:id, :post_id)
      ids = notes.map(&:last).uniq
      repair_markers!(ids)
      state["marker_cursor"] = notes.last&.first
      state["marker_cycle_at"] = Time.current.iso8601 if notes.empty?
      # Bounded audit of persisted translations also catches removals/updates,
      # with exact per-work identity validation in the existing retryable job.
      checks = Note.where.not(upstream_id: nil).where(id: (state["audit_cursor"].to_i + 1)..)
                   .order(:id).limit([limit, 4].min).pluck(:id, :post_id)
      parent_ids = UpstreamCommunityEntry.where(kind: "notes",
        upstream_id: Note.where(id: checks.map(&:first)).select(:upstream_id)).pluck(:parent_id)
      UpstreamMirrorPost.public_catalog.current_identity.where(upstream_id: parent_ids)
                        .includes(:native_post).each { |mirror| request(mirror.native_post) if mirror.native_post }
      state["audit_cursor"] = checks.last&.first
      state["audit_cycle_at"] = Time.current.iso8601 if checks.empty?
    end

    def repair_markers!(ids)
      values = ids.map { |id| Integer(id) }.uniq.join(",")
      return 0 if values.empty?

      Post.connection.update(<<~SQL)
        WITH candidates AS (
          SELECT posts.id, EXISTS (
            SELECT 1 FROM notes WHERE post_id = posts.id AND is_active = true
          ) AS has_active_notes
          FROM posts WHERE id IN (#{values})
        ), due AS (
          SELECT posts.id, candidates.has_active_notes
          FROM posts JOIN candidates USING (id)
          WHERE candidates.has_active_notes = (posts.last_noted_at IS NULL)
          ORDER BY posts.id
          FOR NO KEY UPDATE OF posts SKIP LOCKED
        )
        UPDATE posts
        SET last_noted_at = CASE WHEN due.has_active_notes THEN CURRENT_TIMESTAMP ELSE NULL END
        FROM due WHERE posts.id = due.id
      SQL
    end

    def queue_key(row)
      "upstream_mirror:notes:#{row.id}:#{row.md5}:#{row.native_post_id}"
    end

    # upsert_all deliberately skips Note#update_post. Repair old imports too,
    # otherwise posts#show silently hides notes that already exist locally.
    def repair_marker!(post)
      return if post.last_noted_at.present?

      timestamp = post.notes.active.maximum(:updated_at)
      return unless timestamp

      Post.where(id: post.id, last_noted_at: nil).update_all(last_noted_at: timestamp)
      post.last_noted_at = timestamp
    end

    def request(post)
      repair_marker!(post)
      row = post.upstream_mirror_post
      return false unless eligible?(row) && row.native_post_id == post.id && row.md5 == post.md5
      return false unless Client.enabled?

      settings = UpstreamMirrorSetting.current
      return false if settings.sync_limit("notes").zero?

      state = row.upstream_data.fetch("annotations", {})
      if state["md5"] == row.md5 && state["native_post_id"] == post.id
        return false if state["checked_at"].present? && Time.iso8601(state["checked_at"]) > settings.sync_interval("notes").minutes.ago
        return false if state["retry_at"].present? && Time.iso8601(state["retry_at"]) > Time.current
      end

      granted = Sidekiq.redis { |redis| redis.call("SET", queue_key(row), "1", "NX", "EX", 300) }
      UpstreamMirrorNotesJob.perform_async(row.id, row.md5, post.id, row.upstream_data["created_at"]) if granted
      true
    end

    def eligible?(row)
      row && row.account_scope.blank? && row.archive_key.blank? && row.upstream_state == "available" && row.md5.present? &&
        UpstreamMirrorPost.public_catalog.current_identity.where(id: row.id, md5: row.md5, native_post_id: row.native_post_id).exists?
    end

    def sync!(row, client: Client.new(background: true))
      return false unless eligible?(row) && row.native_post && row.native_post.md5 == row.md5

      identity = row.media_identity
      native_id = row.native_post_id
      created_at = row.upstream_data["created_at"]
      limit = UpstreamMirrorSetting.current.sync_limit("notes")
      return false if limit.zero?

      source = client.post(row.upstream_id)
      unless source["id"] == row.upstream_id && UpstreamMirrorPost.file_md5(source) == row.md5 &&
             (created_at.blank? || source["created_at"].present? && Time.iso8601(source["created_at"]) == Time.iso8601(created_at))
        raise Client::Unavailable, "图注对应的作品编号、文件指纹或上传时间不一致。"
      end

      notes = []
      page = nil
      loop do
        batch = client.notes(row.upstream_id, page: page, limit: limit)
        batch.each do |note|
          unless valid_note?(note, row)
            raise Client::Unavailable, "上游图注的编号、所属作品或坐标无效。"
          end
        end
        notes.concat(batch)
        break if batch.size < limit

        cursor = "b#{batch.map { |note| note.fetch("id").to_i }.min}"
        raise Client::Unavailable, "上游图注分页没有推进。" if page && cursor.delete_prefix("b").to_i >= page.delete_prefix("b").to_i

        page = cursor
      end
      notes = notes.uniq { |note| note.fetch("id") }
      ids = notes.pluck("id")

      row.with_lock do
        return false unless row.media_identity == identity && row.native_post_id == native_id && row.upstream_data["created_at"] == created_at
        owners = Note.where(upstream_id: ids).where.not(post_id: native_id).distinct.pluck(:post_id)
        allowed = UpstreamMirrorPost.public_catalog.where(upstream_id: row.upstream_id, native_post_id: owners).pluck(:native_post_id)
        if (owners - allowed).any?
          raise Client::Unavailable, "图注编号已属于另一件上游作品，已阻止覆盖。"
        end

        UpstreamCommunityEntry.ingest("notes", notes)
        entries = UpstreamCommunityEntry.where(kind: "notes", upstream_id: ids)
        if entries.where.not(parent_id: row.upstream_id).exists?
          raise Client::Unavailable, "图注上游编号与作品关联冲突。"
        end
        # A previous projection may belong to an archived local media identity.
        # This authoritative per-work refresh must also hydrate a new identity.
        entries.update_all(projected: false)
        ReferenceCatalog.project("notes", upstream_ids: ids, limit: ids.size) if ids.any?
        raise Client::Paused, "图注正由另一同步任务处理，下轮重试。" if entries.where(projected: false).exists?

        repair_marker!(row.native_post)
        write_state!(row, "md5" => row.md5, "native_post_id" => native_id, "checked_at" => Time.current.iso8601,
                          "attempts" => 0, "error" => nil, "retry_at" => nil)
      end
      true
    end

    def valid_note?(note, row)
      return false unless note["id"].is_a?(Integer) && note["id"].positive? && note["post_id"] == row.upstream_id
      return false unless %w[x y width height].all? { |key| note[key].is_a?(Numeric) && note[key].finite? && note[key] >= 0 }
      return false unless note["body"].is_a?(String)
      # Upstream allows zero-sized notes (including deletion tombstones).

      width, height = row.native_post.image_width, row.native_post.image_height
      return false if note["x"] + note["width"] > width || note["y"] + note["height"] > height
      return true if row.upstream_data["created_at"].blank? || note["created_at"].blank?

      # Historical upstream imports can precede the post timestamp by seconds.
      # The post's own timestamp and MD5 are independently checked against its source.
      Time.iso8601(note["created_at"]) >= Time.iso8601(row.upstream_data["created_at"]) - 2.minutes
    rescue ArgumentError
      false
    end

    def write_state!(row, state)
      connection = UpstreamMirrorPost.connection
      row.media_identity_scope.where(native_post_id: row.native_post_id).update_all(
        "upstream_data = jsonb_set(upstream_data, '{annotations}', #{connection.quote(state.to_json)}::jsonb, true)"
      )
    end
  end
end
