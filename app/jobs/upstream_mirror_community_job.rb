# frozen_string_literal: true

class UpstreamMirrorCommunityJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 10.minutes.to_i

  def perform(kind, force = false)
    return sync_stream(kind, force) unless kind.in?(%w[comments notes])

    ApplicationRecord.with_timeout(30.seconds.in_milliseconds) { sync_stream(kind, force) }
  end

  private

  def sync_stream(kind, force)
    return unless UpstreamMirror::Client.enabled?

    settings = UpstreamMirrorSetting.current
    return unless settings.sync_due?(kind, force: force)

    limit = settings.sync_limit(kind)
    state = settings.sync_progress.fetch(kind, {}).merge("last_attempt" => Time.current.iso8601)
    UpstreamMirror::PostNotes.maintain!(state, limit: limit) if kind == "notes"
    client = UpstreamMirror::Client.new(background: true)
    if kind == "help"
      sync_help(client, limit, settings, state)
    elsif kind == "users"
      hydrate_users(client, limit, settings, state)
    else
      sync_feed(client, kind, limit, settings, state)
    end
    settings.update_sync_progress!(kind, state.merge("last_sync" => Time.current.iso8601, "error" => nil))
  rescue UpstreamMirror::Client::Error => error
    settings.update_sync_progress!(kind, state.merge("error" => error.message))
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Upstream stream #{kind} deferred: #{error.class}")
    detail = error.is_a?(ActiveRecord::Deadlocked) ? "数据库写入冲突" : "数据库查询超时"
    settings.update_sync_progress!(kind, state.merge("error" => "#{detail}，将在下一轮重试。")) if state
  end

  def sync_feed(client, kind, limit, settings, state)
    sync_record_changes(client, kind, limit, state) if %w[comments forum_topics forum_posts blips artists pools wiki_pages tag_aliases tag_implications].include?(kind)
    recent = if kind == "notes"
               sync_note_changes(client, limit, state)
               client.community(kind, limit: limit)
             else
               client.community(kind, limit: limit)
             end
    UpstreamCommunityEntry.ingest(kind, recent)
    import_saved_comments(limit, state) if kind == "comments" && !state["snapshots_complete"]
    if settings.sync_rescan_due?(kind, state["completed_at"])
      state.except!("cursor", "backfill_complete", "completed_at")
    end
    unless state["backfill_complete"]
      cursor = state["cursor"] || recent.filter_map { |row| row["id"] }.min
      older = cursor ? client.community(kind, page: "b#{cursor}", limit: limit) : []
      older = older.select { |row| row.fetch("id").to_i < cursor.to_i }
      UpstreamCommunityEntry.ingest(kind, older)
      state["cursor"] = older.map { |row| row.fetch("id") }.min || cursor
      state["backfill_complete"] = older.empty?
      state["completed_at"] = Time.current.iso8601 if older.empty?
    end
    if UpstreamMirror::CommunityCatalog::MODELS.key?(kind)
      if kind == "comments"
        UpstreamMirror::CommunityCatalog.project(kind, limit: limit, upstream_ids: recent.map { |row| row.fetch("id") })
        state["projection_cursor"] = UpstreamMirror::CommunityCatalog.project(kind, limit: limit * 3,
          before_upstream_id: state["projection_cursor"])
        schedule_cached_comments
      else
        UpstreamMirror::CommunityCatalog.project(kind, limit: limit * 3)
      end
    elsif UpstreamMirror::ReferenceCatalog::MODELS.key?(kind)
      if kind == "notes"
        UpstreamMirror::PostNotes.project_pending!(state, limit: limit * 3)
      else
        UpstreamMirror::ReferenceCatalog.project(kind, limit: limit * 3)
      end
      recheck_tag_relationships(client, kind, limit, state) if %w[tag_aliases tag_implications].include?(kind)
    end
  end

  # All mutable resources support ApplicationRecord's updated_at range filter.
  # Fix the upper boundary while paginating by id; never skip edits on older IDs.
  def sync_record_changes(client, kind, limit, state)
    state["updates_since"] ||= 1.day.ago.iso8601
    state["updates_through"] ||= Time.current.iso8601
    page = "b#{state["updates_cursor"]}" if state["updates_cursor"]
    records = client.community_changes(kind, since: state["updates_since"], through: state["updates_through"],
      page: page, limit: limit)
    if state["updates_cursor"] && records.any? { |record| record.fetch("id").to_i >= state["updates_cursor"].to_i }
      raise UpstreamMirror::Client::Unavailable, "历史内容更新分页未推进，保留游标重试。"
    end
    UpstreamCommunityEntry.ingest(kind, records)
    if records.size < limit
      state["updates_since"] = (Time.iso8601(state.fetch("updates_through")) - 1.minute).iso8601
      state.except!("updates_cursor", "updates_through")
    else
      state["updates_cursor"] = records.map { |record| record.fetch("id").to_i }.min
    end
  end

  def sync_note_changes(client, limit, state)
    state["updates_since"] ||= 1.day.ago.iso8601
    state["updates_through"] ||= Time.current.iso8601
    page = "b#{state["updates_cursor"]}" if state["updates_cursor"]
    records = client.note_changes(since: state["updates_since"], through: state["updates_through"],
                                 page: page, limit: limit)
    if state["updates_cursor"] && records.any? { |note| note.fetch("id").to_i >= state["updates_cursor"] }
      raise UpstreamMirror::Client::Unavailable, "图注变更分页未推进，保留游标等待重试。"
    end
    UpstreamCommunityEntry.ingest("notes", records)
    UpstreamMirror::ReferenceCatalog.project("notes", limit: limit, upstream_ids: records.map { |row| row.fetch("id") })
    if records.size < limit
      # Overlap protects changes at second boundaries and edits made during a scan.
      state["updates_since"] = (Time.iso8601(state.fetch("updates_through")) - 1.minute).iso8601
      state.except!("updates_cursor", "updates_through")
    else
      state["updates_cursor"] = records.map { |note| note.fetch("id").to_i }.min
    end
  end

  def recheck_tag_relationships(client, kind, limit, state)
    model = UpstreamMirror::ReferenceCatalog::MODELS.fetch(kind)
    pending = model.where(status: %w[pending queued processing]).where.not(upstream_id: nil)
    ids = pending.where(upstream_id: (state["review_cursor"].to_i + 1)..).order(:upstream_id).limit(limit).pluck(:upstream_id)
    ids = pending.order(:upstream_id).limit(limit).pluck(:upstream_id) if ids.empty? && state["review_cursor"]
    if ids.any?
      records = kind == "tag_aliases" ? client.tag_aliases_by_id(ids) : client.tag_implications_by_id(ids)
      UpstreamCommunityEntry.ingest(kind, records)
      UpstreamMirror::ReferenceCatalog.project(kind, limit: ids.size, upstream_ids: ids)
    end
    state["review_cursor"] = ids.last
  end

  def schedule_cached_comments
    scope = UpstreamMirrorPost.where("account_scope = '' AND archive_key = '' AND upstream_state = 'available' AND cached_at IS NOT NULL")
    id = scope.where("comments_checked_at IS NULL OR comments_checked_at < ?", 15.minutes.ago)
              .order(Arel.sql("comments_checked_at ASC NULLS FIRST"), :id).pick(:id)
    UpstreamMirrorCommentsJob.perform_async(id) if id
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    Rails.logger.warn("Upstream cached-comment audit deferred: #{error.class}")
  end

  def sync_help(client, limit, settings, state)
    records = client.help_pages.sort_by { |row| row.fetch("id") }
    UpstreamCommunityEntry.ingest("help", records)
    UpstreamMirror::ReferenceCatalog.project("help", limit: records.size)
    if settings.sync_rescan_due?("help", state["completed_at"])
      state.except!("cursor", "completed_at")
    end
    titles = records.select { |row| row.fetch("id") > state["cursor"].to_i }.first(limit)
    titles.each do |row|
      begin
        page = client.wiki_page(row.fetch("wiki_page"))
        UpstreamCommunityEntry.ingest("wiki_pages", [page])
      rescue UpstreamMirror::Client::Missing
        # The upstream index can contain links to removed wiki pages.
      end
      state["cursor"] = row.fetch("id")
    end
    UpstreamMirror::ReferenceCatalog.project("wiki_pages", limit: limit * 2)
    state["completed_at"] ||= Time.current.iso8601 if titles.empty?
  end

  def hydrate_users(client, limit, settings, state)
    if settings.sync_rescan_due?("users", state["completed_at"])
      state.merge!("cursor" => nil, "rescan" => true, "completed_at" => nil)
    end
    source = User.where.not(upstream_id: nil)
    source = source.where("upstream_profile_checked_at IS NULL OR upstream_profile_checked_at < ?", 1.day.ago) unless state["rescan"]
    users = source
                .where(id: (state["cursor"].to_i + 1)..).order(:id).limit(limit).pluck(:id, :upstream_id)
    UpstreamMirror::ShadowUsers.resolve(client.users(users.map(&:last)), authoritative: true) if users.any?
    state["cursor"] = users.last&.first
    if users.empty?
      state["completed_at"] = Time.current.iso8601 if state["rescan"] || state["completed_at"].nil?
      state["rescan"] = false
    end
  end

  def import_saved_comments(limit, state)
    snapshots = UpstreamMirrorPost.public_catalog.where(id: (state["snapshot_cursor"].to_i + 1)..)
                                  .where.not(upstream_comments: []).order(:id).limit([limit, 30].min)
    snapshots.each do |post|
      records = post.upstream_comments.map { |comment| comment.merge("post_id" => post.upstream_id) }
      known = UpstreamCommunityEntry.where(kind: "comments", upstream_id: records.pluck("id")).pluck(:upstream_id).to_set
      UpstreamCommunityEntry.ingest("comments", records.reject { |record| known.include?(record["id"].to_i) })
      state["snapshot_cursor"] = post.id
    end
    state["snapshots_complete"] = true if snapshots.empty?
  end
end
