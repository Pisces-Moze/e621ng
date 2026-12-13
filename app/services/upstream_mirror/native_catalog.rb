# frozen_string_literal: true

module UpstreamMirror
  module NativeCatalog
    module_function

    def sync_posts(relation, limit:, refresh: false)
      system_id = User.find_by(name: Danbooru.config.system_user)&.id
      return unless system_id

      processed_ids = []
      post_ids = []
      relation = relation.public_catalog
      candidates = relation.reorder(relation.order_values.presence || :id).limit(limit).pluck(:id)
      candidates.each_slice(20) do |ids|
        sync_post_batch(relation.where(id: ids), system_id, processed_ids, post_ids)
      end
      if post_ids.any?
        mirrors = UpstreamMirrorPost.public_catalog.current_identity.where(native_post_id: post_ids).to_a
        mirrors.each do |row|
          ReferenceCatalog.project("notes", upstream_ids: UpstreamCommunityEntry.where(kind: "notes", parent_id: row.upstream_id).pluck(:upstream_id), limit: 500)
        end
        UpstreamMirrorNotesBatchJob.enqueue(mirrors)
        Post.document_store.import(query: ["posts.id IN (?)", post_ids])
        Post.document_store.refresh_index! if refresh
      end
    rescue StandardError
      processed_ids.each_slice(40) do |ids|
        UpstreamMirrorPost.where(id: ids, native_projected: true).update_all(native_projected: false)
      end
      raise
    end

    def sync_post_batch(relation, system_id, processed_ids, post_ids)
      UpstreamMirrorPost.transaction do
        rows = relation.reorder(:id).lock("FOR UPDATE OF upstream_mirror_posts SKIP LOCKED").to_a
        categories = Tag.where(name: rows.flat_map(&:tag_names).uniq).pluck(:name, :category).to_h
        users = rows.filter_map do |row|
          { "uploader_id" => row.uploader_id, "uploader_name" => row.uploader_name } if row.uploader_id
        end
        users.concat(rows.filter_map { |row| { "id" => row.upstream_data["approver_id"] } if row.upstream_data["approver_id"] })
        authors = ShadowUsers.resolve(users)
        new_rows, existing_rows = rows.partition { |row| row.native_post_id.nil? }
        new_rows = new_rows.select { |row| usable?(row) }.uniq(&:md5)
        if new_rows.any?
          inserted = Post.insert_all(new_rows.map { |row| attributes(row, categories).merge(moderation_attributes(row, authors, defaults: true), uploader_id: authors.fetch(row.uploader_id, system_id), uploader_ip_addr: "127.0.0.1") },
                                     unique_by: :index_posts_on_md5, returning: %w[id md5]).to_a.index_by { |record| record.fetch("md5") }
          imported_upstream_ids = new_rows.filter_map do |row|
            entry = inserted[row.md5]
            next unless entry

            row.update_columns(native_post_id: entry.fetch("id"))
            post_ids << entry.fetch("id")
            row.upstream_id
          end
          # A replacement file can require re-projecting unchanged note and comment IDs.
          UpstreamCommunityEntry.where("kind IN ('notes', 'comments')").where(parent_id: imported_upstream_ids, projected: true)
                                .update_all(projected: false)
        end
        posts = Post.where(id: existing_rows.map(&:native_post_id)).index_by(&:id)
        existing_rows.each do |row|
          post = posts[row.native_post_id]
          next unless post

          if usable?(row)
            next if row.md5 != post.md5

            values = attributes(row, categories).except(:created_at)
            values.merge!(moderation_attributes(row, authors))
            values[:uploader_id] = authors[row.uploader_id] if authors.key?(row.uploader_id)
            values[:created_at] = row.upstream_data["created_at"] if row.upstream_data["created_at"].present?
            values.select! do |name, value|
              Post.type_for_attribute(name.to_s).cast(value) != post.read_attribute(name)
            end
            post.update_columns(values.merge(updated_at: Time.current)) if values.any?
          end
          post_ids << post.id
        end
        count_tags(rows, posts)
        row_ids = rows.map(&:id)
        processed_ids.concat(row_ids)
        UpstreamMirrorPost.where(id: row_ids).update_all(native_projected: true)
      end
    end

    def sync_tags(limit: 4_000, relation: UpstreamMirrorTag.all)
      UpstreamMirrorTag.transaction do
        rows = relation.where(native_projected: false).order(:id).limit(limit).lock("FOR UPDATE SKIP LOCKED").to_a
        entries = rows.reverse.uniq(&:name).map do |row|
          { name: row.name, category: row.category, upstream_post_count: row.upstream_payload["post_count"].to_i, upstream_id: row.id }
        end
        if entries.any?
          Tag.upsert_all(entries.sort_by { |entry| entry[:name] }, unique_by: :index_tags_on_name,
                        on_duplicate: Arel.sql(<<~SQL.squish))
            upstream_id = EXCLUDED.upstream_id, category = EXCLUDED.category, upstream_post_count = EXCLUDED.upstream_post_count
            WHERE tags.upstream_id IS NULL OR tags.upstream_id = EXCLUDED.upstream_id
          SQL
        end
        UpstreamMirrorTag.where(id: rows.map(&:id)).update_all(native_projected: true)
      end
    end

    def hydrate_tag_categories(names, client: Client.new)
      unknown = names - UpstreamMirrorTag.where(name: names).pluck(:name)
      return if unknown.empty?

      records = client.tags_for_names(unknown.first(100))
      UpstreamMirrorTag.ingest(records)
      sync_tags(relation: UpstreamMirrorTag.where(name: records.pluck("name")))
    end

    def backfill_tag_numbers(batch_size: 1_000)
      filled = 0
      UpstreamMirrorTag.where(native_projected: true).in_batches(of: batch_size, load: false) do |batch|
        source_ids = batch.select(:id).to_sql
        filled += Tag.connection.update(<<~SQL.squish)
          UPDATE tags
          SET upstream_id = mirror.id
          FROM upstream_mirror_tags AS mirror
          WHERE mirror.id IN (#{source_ids}) AND tags.name = mirror.name AND tags.upstream_id IS NULL
            AND NOT EXISTS (
              SELECT 1 FROM upstream_mirror_tags AS other
              WHERE other.name = mirror.name AND other.id <> mirror.id
            )
        SQL
      end
      filled
    end

    def count_existing_tags(limit: 12_000, relation: UpstreamMirrorPost.all)
      pending = relation.public_catalog.where(native_counted_tags: nil).where.not(native_post_id: nil)
      pending.order(:id).limit(limit).pluck(:id).each_slice(40) do |ids|
        UpstreamMirrorPost.transaction do
          rows = pending.where(id: ids).order(:id).lock("FOR UPDATE SKIP LOCKED").to_a
          posts = Post.where(id: rows.map(&:native_post_id)).select(:id, :is_deleted).index_by(&:id)
          count_tags(rows, posts)
        end
      end
    end

    def count_tags(rows, posts)
      delta = Hash.new(0)
      categories = {}
      updates = []
      rows.each do |row|
        next unless row.native_post_id

        tags = row.upstream_state == "available" || row.cached_at.present? ? row.tag_names : []
        tags = [] if posts[row.native_post_id]&.is_deleted?
        previous = row.native_counted_tags || []
        next if row.native_counted_tags == tags

        (tags - previous).each { |name| delta[name] += 1 }
        (previous - tags).each { |name| delta[name] -= 1 }
        row.upstream_data.fetch("tag_categories", {}).each do |category, names|
          names.each { |name| categories[name] = TagCategory::MAPPING.fetch(category, 0) }
        end
        row.artist_tags.each { |name| categories[name] = Tag.categories.artist }
        updates << { id: row.id, tags: tags }
      end
      return if updates.empty?

      increments = delta.reject { |_, change| change.zero? }
      seeds = increments.keys.sort.filter_map do |name|
        { name: name, category: categories.fetch(name, 0) } if increments[name].positive?
      end
      Tag.insert_all(seeds, unique_by: :index_tags_on_name) if seeds.any?
      unless increments.empty?
        Tag.where(name: increments.keys).order(:name).lock.pluck(:id)
        connection = Tag.connection
        connection.execute(<<~SQL)
          UPDATE tags
          SET mirrored_post_count = GREATEST(0, tags.mirrored_post_count + changes.value::integer)
          FROM jsonb_each_text(#{connection.quote(increments.to_json)}::jsonb) AS changes(key, value)
          WHERE tags.name = changes.key
        SQL
      end
      connection = UpstreamMirrorPost.connection
      connection.execute(<<~SQL)
        UPDATE upstream_mirror_posts AS mirror SET native_counted_tags = ARRAY(SELECT jsonb_array_elements_text(updates.tags))
        FROM jsonb_to_recordset(#{connection.quote(updates.to_json)}::jsonb) AS updates(id bigint, tags jsonb)
        WHERE mirror.id = updates.id AND mirror.id IN (#{updates.map { |update| Integer(update.fetch(:id)) }.join(',')})
      SQL
    end

    def usable?(row)
      row.md5.present? && row.file_ext.present? && (row.cached_at.present? || row.original_url.present? || row.preview_url.present?)
    end

    def moderation_attributes(row, authors, defaults: false)
      details = row.upstream_data
      flags = details.fetch("moderation", {})
      values = {}
      %w[pending flagged].each do |flag|
        values[:"is_#{flag}"] = flags[flag] == true if defaults || flags.key?(flag)
      end
      values[:approver_id] = authors[details["approver_id"]] if defaults || details.key?("approver_id")
      values
    end

    def attributes(row, categories)
      details = row.upstream_data
      counts = row.tag_names.map { |name| categories.fetch(name, 0) }.tally
      category_columns = TagCategory::CANONICAL_MAPPING.to_h do |name, id|
        [:"tag_count_#{name.downcase}", counts.fetch(id, 0)]
      end
      {
        md5: row.md5, file_ext: row.file_ext, file_size: row.file_size.to_i, rating: row.rating.presence || "q",
        image_width: [details["width"].to_i, 1].max, image_height: [details["height"].to_i, 1].max,
        created_at: details["created_at"] || Time.at(0).utc, duration: details["duration"],
        description: row.description.to_s, tag_string: row.tag_names.join(" "), tag_count: row.tag_names.size,
        source: Array(details["sources"]).join("\n"), hotness: details["hotness"].to_f
      }.merge(category_columns)
    end
  end
end
