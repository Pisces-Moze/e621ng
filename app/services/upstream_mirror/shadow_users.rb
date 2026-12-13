# frozen_string_literal: true

module UpstreamMirror
  module ShadowUsers
    module_function

    def resolve(rows, authoritative: false)
      names = {}
      rows.each do |row|
        id = row["creator_id"] || row["uploader_id"] || row["id"]
        name = row["creator_name"] || row["uploader_name"] || row["name"]
        names[id] = name.presence || names[id] if id.to_i.positive?
      end
      return {} if names.empty?

      existing = User.where(upstream_id: names.keys).pluck(:upstream_id, :upstream_name).to_h
      changed = names.reject do |id, name|
        existing.key?(id) && (name.blank? || existing[id] == name || (!authoritative && existing[id].present?))
      end
      now = Time.current
      update_name = authoritative ? "COALESCE(EXCLUDED.upstream_name, users.upstream_name)" :
                                     "COALESCE(users.upstream_name, EXCLUDED.upstream_name)"
      User.upsert_all(changed.sort_by { |id, _| id.to_i }.map do |id, name|
        { upstream_id: id, upstream_name: name, name: "~e621-#{id}", password_hash: "",
          level: UserLevel::MEMBER, created_at: now, updated_at: now }
      end, unique_by: :index_users_on_upstream_id, on_duplicate: Arel.sql(
        "upstream_name = #{update_name}"
      )) if changed.any?
      if authoritative
        profiles = rows.select { |row| row.key?("avatar_id") && names.key?(row["id"]) }
        profiles.sort_by { |row| row["id"].to_i }.each do |row|
          # Remote artwork IDs must never be assigned to users.avatar_id (a local FK).
          User.where(upstream_id: row["id"]).update_all(
            upstream_profile: row.slice("avatar_id", "has_cropped_avatar", "updated_at", "post_upload_count", "comment_count"),
            upstream_profile_checked_at: now
          )
          UserAvatarUrlCache.invalidate(User.where(upstream_id: row["id"]).pick(:id))
        end
      end
      User.where(upstream_id: names.keys).pluck(:upstream_id, :id).to_h
    end
  end
end
