# frozen_string_literal: true

module UpstreamMirror
  module CommunityCatalog
    MODELS = { "comments" => Comment, "forum_topics" => ForumTopic, "forum_posts" => ForumPost,
               "blips" => Blip }.freeze
    module_function

    def project(kind, limit: 500, parent_id: nil, upstream_ids: nil, before_upstream_id: nil)
      entries = UpstreamCommunityEntry.where(kind: kind, projected: false)
      entries = entries.where(parent_id: parent_id) if parent_id
      entries = entries.where(upstream_id: upstream_ids) if upstream_ids
      entries = entries.where(upstream_id: ...before_upstream_id) if before_upstream_id
      if kind == "forum_posts"
        entries = entries.where(parent_id: ForumTopic.where.not(upstream_id: nil).select(:upstream_id))
      end
      UpstreamCommunityEntry.transaction do
        entries = entries.order(upstream_id: :desc).limit(limit).lock("FOR UPDATE SKIP LOCKED").to_a
        return if entries.empty?

        users = ShadowUsers.resolve(entries.map(&:payload))
        parents = parents_for(kind, entries)
        category_id = forum_category.id if kind == "forum_topics"
        rows = entries.filter_map do |entry|
          next if kind == "comments" && !parents[entry.id]

          attributes_for(kind, entry, users, parents, category_id)
        end
        model = MODELS.fetch(kind)
        update_only = rows.first&.keys&.-(%i[upstream_id created_at post_id])
        if rows.any? && kind == "comments"
          assignments = (update_only - %i[score upstream_score]).map { |key| "#{model.connection.quote_column_name(key)} = EXCLUDED.#{model.connection.quote_column_name(key)}" }
          assignments << "score = comments.score - comments.upstream_score + EXCLUDED.upstream_score"
          assignments << "upstream_score = EXCLUDED.upstream_score"
          model.upsert_all(rows, unique_by: :index_comments_on_upstream_identity,
            on_duplicate: Arel.sql(assignments.join(", ")), record_timestamps: false)
        elsif rows.any?
          model.upsert_all(rows, unique_by: :upstream_id, update_only: update_only, record_timestamps: false)
        end
        if kind == "comments"
          # Keep unresolved identities in staging. The rolling cursor revisits them on the next pass.
          projected_ids = rows.pluck(:upstream_id).to_set
          UpstreamCommunityEntry.where(id: entries.filter_map { |entry| entry.id if projected_ids.include?(entry.upstream_id) })
                                .update_all(projected: true)
          return entries.last.upstream_id
        end
        UpstreamCommunityEntry.where(id: entries.map(&:id)).update_all(projected: true)
        relink_blips(entries) if kind == "blips"
      end
    end

    def parents_for(kind, entries)
      ids = entries.filter_map(&:parent_id).uniq
      case kind
      when "comments"
        assignments = UpstreamMirrorPost.reference_parents(entries)
        rows = UpstreamMirrorPost.public_catalog.where(native_post_id: assignments.values.compact)
                                 .includes(:native_post).index_by(&:native_post_id)
        prior = Comment.where(upstream_id: entries.map(&:upstream_id)).pluck(:upstream_id, :post_id).group_by(&:first)
        owners = UpstreamMirrorPost.public_catalog.where(native_post_id: prior.values.flatten(1).map(&:last).uniq)
                                  .pluck(:native_post_id, :upstream_id).to_h
        entries.each_with_object({}) do |entry, result|
          row = rows[assignments[entry.id]]
          next unless row&.upstream_id == entry.parent_id

          old_post_ids = prior.fetch(entry.upstream_id, []).map(&:last) - [row&.native_post_id]
          next unless old_post_ids.all? { |id| owners[id] == entry.parent_id }
          next unless row&.native_post && row.md5 == row.native_post.md5
          next unless entry.payload["post_id"] == row.upstream_id
          next if entry.payload["created_at"].present? && row.upstream_data["created_at"].present? &&
            Time.iso8601(entry.payload["created_at"]) < Time.iso8601(row.upstream_data["created_at"]) - 2.minutes
          result[entry.id] = row.native_post_id
        end
      when "forum_posts"
        ForumTopic.where(upstream_id: ids).pluck(:upstream_id, :id).to_h
      when "blips"
        Blip.where(upstream_id: ids).pluck(:upstream_id, :id).to_h
      else
        {}
      end
    end

    def attributes_for(kind, entry, users, parents, category_id)
      data = entry.payload
      user = users[data["creator_id"]]
      return unless user

      hidden = data["is_hidden"] == true || data["is_deleted"] == true
      created_at = data["created_at"].presence || Time.current
      attrs = { upstream_id: entry.upstream_id, creator_id: user, updater_id: user,
                creator_ip_addr: "127.0.0.1", created_at: created_at, updated_at: data["updated_at"].presence || created_at }
      body = hidden ? "" : data["body"].to_s
      parent = parents[entry.parent_id]
      case kind
      when "comments"
        attrs.merge(post_id: parents.fetch(entry.id), body: body, score: data["score"].to_i, upstream_score: data["score"].to_i, is_hidden: hidden,
                    is_sticky: data["is_sticky"] == true, do_not_bump_post: data["do_not_bump_post"] == true)
      when "forum_topics"
        attrs.merge(title: hidden ? "上游隐藏主题" : data["title"].to_s, category_id: category_id,
                    is_hidden: hidden, is_sticky: data["is_sticky"] == true, is_locked: data["is_locked"] == true,
                    response_count: data["response_count"].to_i, last_bumped_at: data["last_bumped_at"].presence || created_at)
      when "forum_posts"
        attrs.merge(topic_id: parent, body: body, is_hidden: hidden, vote_score: data["vote_score"])
      when "blips"
        attrs.merge(body: body, is_deleted: hidden, response_to: parent)
      end
    end

    def forum_category
      ForumCategory.find_or_create_by!(name: "上游论坛") do |category|
        category.can_view = UserLevel::ANONYMOUS
        category.cat_order = 100
      end
    end

    def relink_blips(entries)
      Blip.connection.execute(<<~SQL)
        UPDATE blips AS child SET response_to = parent.id
        FROM upstream_community_entries AS entry
        JOIN blips AS parent ON parent.upstream_id = entry.parent_id
        WHERE entry.kind = 'blips' AND child.upstream_id = entry.upstream_id
          AND entry.parent_id IN (#{entries.map(&:upstream_id).join(", ")})
          AND child.response_to IS DISTINCT FROM parent.id
      SQL
    end
  end
end
