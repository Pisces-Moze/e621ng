# frozen_string_literal: true

module UpstreamMirror
  module ReferenceCatalog
    MODELS = { "wiki_pages" => WikiPage, "help" => HelpPage, "artists" => Artist, "pools" => Pool,
               "notes" => Note, "tag_aliases" => TagAlias, "tag_implications" => TagImplication }.freeze
    ARCHIVES = %w[post_versions wiki_page_versions].freeze
    NATURAL_KEYS = { "wiki_pages" => :title, "help" => :name, "artists" => :name }.freeze
    module_function

    def project(kind, limit:, upstream_ids: nil, after_upstream_id: nil)
      model = MODELS.fetch(kind)
      pending = UpstreamCommunityEntry.where(kind: kind, projected: false)
      pending = pending.where(upstream_id: upstream_ids) if upstream_ids
      if kind == "notes"
        pending = pending.where(upstream_id: (after_upstream_id + 1)..) if after_upstream_id
      end

      UpstreamCommunityEntry.transaction do
        entries = pending.order(upstream_id: kind == "notes" ? :asc : :desc).limit(limit).lock("FOR UPDATE SKIP LOCKED").to_a
        return if entries.empty?

        last_scanned_id = entries.last.upstream_id
        if kind == "notes"
          mapped_ids = UpstreamMirrorPost.public_catalog.where(upstream_id: entries.filter_map(&:parent_id))
                                         .where.not(native_post_id: nil).distinct.pluck(:upstream_id).to_set
          entries = entries.select { |entry| mapped_ids.include?(entry.parent_id) }
          return last_scanned_id if entries.empty?
        end

        source_rows = entries.map(&:payload).flat_map do |row|
          creator_id = row["creator_id"] || row["updater_id"]
          users = []
          users << { "creator_id" => creator_id, "creator_name" => row["creator_name"] || row["updater_name"] } if creator_id
          users << { "id" => row["linked_user_id"] } if row["linked_user_id"]
          users << { "id" => row["approver_id"], "name" => row["approver_name"] } if %w[tag_aliases tag_implications].include?(kind) && row["approver_id"]
          users
        end
        authors = ShadowUsers.resolve(source_rows)
        system_id = User.find_by(name: Danbooru.config.system_user)&.id
        posts = post_map(kind, entries)
        rows = entries.filter_map { |entry| attributes(kind, entry, authors, system_id, posts) }
        if kind == "notes"
          mirrors = UpstreamMirrorPost.public_catalog.where(upstream_id: entries.map(&:parent_id))
                                     .includes(:native_post).to_a.group_by(&:native_post_id)
          rows.select! do |row|
            source = entries.find { |entry| entry.upstream_id == row[:upstream_id] }
            matches = mirrors.fetch(row[:post_id], []).select { |mirror| mirror.upstream_id == source.parent_id }
            matches.one? && matches.first.native_post&.md5 == matches.first.md5 &&
              UpstreamMirror::PostNotes.valid_note?(source.payload, matches.first)
          end
        end
        if (key = NATURAL_KEYS[kind])
          existing = model.where(key => rows.pluck(key)).pluck(key, :upstream_id).to_h
          rows = rows.reject { |row| existing.key?(row[key]) && existing[row[key]] != row[:upstream_id] }
        end
        if kind == "notes" && rows.any?
          owners = Note.where(upstream_id: rows.pluck(:upstream_id)).pluck(:upstream_id, :post_id).group_by(&:first)
          rows.reject! do |row|
            source = entries.find { |entry| entry.upstream_id == row[:upstream_id] }
            other = owners.fetch(row[:upstream_id], []).map(&:last) - [row[:post_id]]
            allowed = UpstreamMirrorPost.public_catalog.where(upstream_id: source.parent_id, native_post_id: other).pluck(:native_post_id)
            (other - allowed).any?
          end
        end
        if rows.any?
          fields = rows.first.keys - %i[upstream_id created_at post_id]
          unique_key = kind == "notes" ? :index_notes_on_upstream_identity : :upstream_id
          model.upsert_all(rows, unique_by: unique_key, update_only: fields, record_timestamps: false)
        end
        sync_artist_urls(entries) if kind == "artists"
        if kind == "notes"
          post_ids = rows.pluck(:post_id).uniq
          active_ids = Note.active.where(post_id: post_ids).distinct.pluck(:post_id)
          write_note_markers(active_ids, Time.current)
          write_note_markers(post_ids - active_ids, nil)
          imported_ids = rows.pluck(:upstream_id)
          UpstreamCommunityEntry.where(id: entries.select { |entry| imported_ids.include?(entry.upstream_id) }.map(&:id)).update_all(projected: true)
          return last_scanned_id
        else
          UpstreamCommunityEntry.where(id: entries.map(&:id)).update_all(projected: true)
        end
      end
      Cache.delete("help_index") if kind == "help"
    end

    def write_note_markers(ids, time)
      return if ids.empty?

      posts = Post.where(id: ids)
      posts = posts.where.not(last_noted_at: nil) if time.nil?
      available = posts.order(:id).lock("FOR NO KEY UPDATE SKIP LOCKED").select(:id)
      Post.where(id: available).update_all(last_noted_at: time)
    end

    def post_map(kind, entries)
      ids = case kind
            when "pools" then entries.flat_map { |entry| Array(entry.payload["post_ids"]) }.uniq
            when "wiki_pages" then entries.flat_map { |entry| Array(entry.payload["featured_posts"]) }.uniq
            when "notes"
              # The upstream feed describes the current media, not a frozen archived file.
              current = UpstreamMirrorPost.public_catalog.current_identity.where(upstream_id: entries.map(&:parent_id))
                                          .where.not(native_post_id: nil).pluck(:upstream_id, :native_post_id).to_h
              return entries.to_h { |entry| [entry.id, current[entry.parent_id]] }
            else return {}
            end
      UpstreamMirrorPost.unambiguous_public_ids(ids).where.not(native_post_id: nil)
                        .pluck(:upstream_id, :native_post_id).to_h
    end

    def attributes(kind, entry, authors, system_id, posts)
      row = entry.payload
      created_at = row["created_at"].presence || Time.current
      user_id = authors[row["creator_id"] || row["updater_id"]] || system_id
      common = { upstream_id: entry.upstream_id, creator_id: user_id, created_at: created_at,
                 updated_at: row["updated_at"].presence || created_at }
      case kind
      when "wiki_pages"
        common.merge(title: row.fetch("title"), body: row["is_deleted"] ? "" : row["body"].to_s,
                     updater_id: user_id, is_locked: row["is_locked"] == true, is_deleted: row["is_deleted"] == true,
                     other_names: Array(row["other_names"]), parent: row["parent"],
                     featured_posts: Array(row["featured_posts"]).filter_map { |id| posts[id] })
      when "help"
        common.except(:creator_id).merge(name: row.fetch("name"), title: row["title"].to_s,
                                        wiki_page: row.fetch("wiki_page"), related: Array(row["related"]).join(", "))
      when "artists"
        common.merge(name: row.fetch("name"), group_name: row["group_name"].to_s,
                     is_active: row["is_active"] != false, other_names: Array(row["other_names"]),
                     linked_user_id: authors[row["linked_user_id"]], is_locked: row["is_locked"] == true)
      when "pools"
        common.merge(name: row.fetch("name"), description: row["description"], is_active: row["is_active"] != false,
                     category: row["category"].presence || "series",
                     post_ids: Array(row["post_ids"]).filter_map { |id| posts[id] })
      when "notes"
        return unless posts[entry.id]

        common.merge(post_id: posts.fetch(entry.id), creator_ip_addr: "127.0.0.1",
                     x: row["x"].to_i, y: row["y"].to_i, width: row["width"].to_i, height: row["height"].to_i,
                     version: row["version"].to_i, is_active: row["is_active"] != false, body: row["body"].to_s)
      when "tag_aliases", "tag_implications"
        return unless row["status"].to_s.match?(/\A(?:active|deleted|pending|processing|queued|retired|error: .*)\z/)

        attrs = common.merge(antecedent_name: row.fetch("antecedent_name"), consequent_name: row.fetch("consequent_name"),
                             creator_ip_addr: "127.0.0.1", status: row.fetch("status"), reason: row["reason"].to_s,
                             approver_id: authors[row["approver_id"]])
        if kind == "tag_aliases"
          attrs.merge(post_count: row["post_count"].to_i)
        else
          attrs.merge(descendant_names: Array(row["descendant_names"]))
        end
      end
    end

    def sync_artist_urls(entries)
      local_ids = Artist.where(upstream_id: entries.map(&:upstream_id)).pluck(:upstream_id, :id).to_h
      known_urls = ArtistUrl.where(artist_id: local_ids.values).pluck(:artist_id, :url).to_set
      rows = entries.flat_map do |entry|
        artist_id = local_ids[entry.upstream_id]
        next [] unless artist_id

        Array(entry.payload["urls"]).filter_map do |value|
          raw = value.is_a?(Hash) ? value["url"] : value
          next if raw.blank?

          active, url = ArtistUrl.parse_prefix(raw)
          next unless url.match?(%r{\Ahttps?://}i) && known_urls.add?([artist_id, url])

          { artist_id: artist_id, url: url, normalized_url: ArtistUrl.normalize(url),
            is_active: active && (!value.is_a?(Hash) || value["is_active"] != false) }
        end
      end
      ArtistUrl.insert_all(rows) if rows.any?
    end
  end
end
