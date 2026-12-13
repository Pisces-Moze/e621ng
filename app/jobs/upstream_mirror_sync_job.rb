# frozen_string_literal: true

class UpstreamMirrorSyncJob
  include Sidekiq::Job

  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 10.minutes.to_i

  def perform(force = false)
    return unless UpstreamMirror::Client.enabled?

    @settings = UpstreamMirrorSetting.current
    @client = UpstreamMirror::Client.new(background: true)
    ApplicationRecord.with_timeout(30.seconds.in_milliseconds) do
      run_stream("posts", force) do |state|
        if @settings.post_backfill_complete? && @settings.sync_rescan_due?("posts", state["completed_at"])
          @settings.update!(post_backfill_complete: false, post_cursor: nil)
          state.delete("completed_at")
        end
        sync_changes
        sync_posts
        recheck_metadata
        state["completed_at"] ||= Time.current.iso8601 if @settings.post_backfill_complete?
      end
    end
    run_stream("tags", force) do
      sync_tags
      indexed = UpstreamMirrorTag.where(UpstreamMirrorTag.arel_table[:name].eq(Tag.arel_table[:name]))
      names = Tag.where("mirrored_post_count > 0").where.not(indexed.arel.exists)
                 .order(mirrored_post_count: :desc).limit(@settings.sync_limit("tags")).pluck(:name)
      UpstreamMirror::NativeCatalog.hydrate_tag_categories(names, client: @client)
    end
    warm_idle_media
    errors = %w[posts tags].filter_map { |kind| @settings.sync_progress.dig(kind, "error") }
    @settings.update!(last_synced_at: errors.empty? ? Time.current : @settings.last_synced_at, last_error: errors.first)
  end

  private

  def run_stream(kind, force)
    return unless @settings.sync_due?(kind, force: force)

    state = @settings.sync_progress.fetch(kind, {}).merge("last_attempt" => Time.current.iso8601)
    yield state
    @settings.update_sync_progress!(kind, state.merge("last_sync" => Time.current.iso8601, "error" => nil))
  rescue UpstreamMirror::Client::Error => error
    @settings.update_sync_progress!(kind, state.merge("error" => error.message))
  rescue ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    reason = error.is_a?(ActiveRecord::Deadlocked) ? "数据库写入发生冲突" : "数据库查询超时"
    Rails.logger.warn("Upstream sync #{kind} deferred: #{error.class}")
    @settings.update_sync_progress!(kind, state.merge("error" => "#{reason}，将在下次同步时重试。"))
  end

  def sync_changes
    observed_at = Time.current
    cursor = @settings.post_change_cursor
    query = cursor ? "status:any change:>#{cursor} order:change_asc" : "status:any order:change"
    records = @client.posts(tags: query, limit: @settings.sync_limit("posts"))
    return if records.empty?

    next_cursor = records.filter_map { |record| Integer(record["change_seq"], exception: false) }.max
    UpstreamMirrorPost.ingest(records, observed_at: observed_at)
    @settings.update!(post_change_cursor: next_cursor) if next_cursor && (cursor.nil? || next_cursor > cursor)
  end

  def sync_posts
    observed_at = Time.current
    UpstreamMirrorPost.ingest(@client.posts(limit: [60, @settings.sync_limit("posts")].min), observed_at: observed_at)
    return if @settings.post_backfill_complete?

    observed_at = Time.current
    page = "b#{@settings.post_cursor}" if @settings.post_cursor
    records = @client.posts(page: page, limit: @settings.sync_limit("posts"))
    UpstreamMirrorPost.ingest(records, observed_at: observed_at)
    next_cursor = records.map { |post| post.fetch("id").to_i }.min
    @settings.update!(post_cursor: next_cursor || @settings.post_cursor,
                      post_backfill_complete: records.empty?)
  end

  def sync_tags
    page = "b#{@settings.tag_cursor}" if @settings.tag_cursor
    limit = @settings.sync_limit("tags")
    records = limit == 100 ? @client.tags(page: page) : @client.tags(page: page, limit: limit)
    UpstreamMirrorTag.ingest(records)
    if records.empty?
      @settings.update!(tag_cursor: nil, tag_cycle_completed_at: Time.current)
    elsif page || @settings.tag_cycle_completed_at.nil? ||
          @settings.sync_rescan_due?("tags", @settings.tag_cycle_completed_at.iso8601)
      @settings.update!(tag_cursor: records.map { |tag| tag.fetch("id").to_i }.min)
    end
  end

  def recheck_metadata
    stale = UpstreamMirrorPost.public_catalog.current_identity.where(checked_at: ...[@settings.sync_rescan_days("posts"), 1].max.days.ago).order(:checked_at)
    incomplete = UpstreamMirrorPost.where("account_scope = '' AND archive_key = '' AND upstream_state = 'available'")
                                   .where("upstream_data ->> 'created_at' IS NULL").order(:id)
    ids = (incomplete.where.not(cached_at: nil).limit(40).pluck(:upstream_id) +
           stale.where.not(cached_at: nil).limit(40).pluck(:upstream_id) +
           incomplete.limit(200).pluck(:upstream_id) + stale.limit(40).pluck(:upstream_id)).uniq
          .first(@settings.sync_limit("posts"))
    return if ids.empty?

    observed_at = Time.current
    rows = @client.posts(tags: "status:any id:#{ids.join(',')}", limit: ids.size)
    rows = rows.select { |row| ids.include?(Integer(row["id"], exception: false)) }
    refreshed = UpstreamMirrorPost.ingest(rows, observed_at: observed_at)
    UpstreamMirrorNotesBatchJob.enqueue(refreshed.select { |row| row.native_post_id.present? })
    found = refreshed.map(&:upstream_id)
    # A search result can omit an accessible post. Only a direct request can mark it missing.
    UpstreamMirrorPost.public_catalog.current_identity.where(upstream_id: ids - found, checked_at: ...observed_at)
                      .order(:checked_at).limit(2).each { |post| post.refresh!(@client) }
  end

  def warm_idle_media
    now = Time.current
    @settings.with_lock do
      last_run = @settings.last_idle_cache_at
      return if last_run && now - last_run < @settings.idle_interval_minutes.minutes
      return unless @settings.idle_cache_allowed?(now: now)

      ids = UpstreamMirrorPost.public_catalog.current_identity.pending_media.order(upstream_id: :desc)
                              .limit(@settings.idle_batch_size).map { |row| [row.id, row.media_identity] }
      return if ids.empty?

      slots = Array.new(@settings.idle_concurrency) { [] }
      ids.each_with_index { |id, index| slots[index % slots.size] << id }
      jobs = slots.each_with_index.filter_map do |ids_for_slot, slot|
        UpstreamMirrorIdleCacheJob.perform_async(slot, ids_for_slot) if ids_for_slot.any?
      end
      @settings.update!(last_idle_cache_at: now) if jobs.any?
    end
  end
end
