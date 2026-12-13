# frozen_string_literal: true

module UpstreamMirror
  module Avatars
    module_function

    def enqueue(users)
      ids = Array(users).compact.select { |user| user.upstream_id && (user.upstream_profile_checked_at.nil? || user.upstream_profile_checked_at < 1.day.ago) }.map(&:upstream_id)
      return if ids.empty? || !Client.enabled?
      Sidekiq.redis do |redis|
        redis.call("SADD", "upstream_mirror:avatar-users", *ids)
        UpstreamMirrorUserProfilesJob.perform_async if redis.call("SET", "upstream_mirror:avatar-users-scheduled", "1", "NX", "EX", 60)
      end
    end

    # One metadata request for an entire visible page, rather than one per <img>.
    def prepare(users)
      return unless Client.enabled? && UpstreamMirrorSetting.current.sync_limit("users").positive?
      users = Array(users).compact.uniq(&:id)
      pending = users.select { |user| user.upstream_id && user.upstream_profile_checked_at.nil? }.first(100)
      if pending.any?
        ids = pending.map(&:upstream_id)
        records = Client.new.users(ids).select { |record| ids.include?(record["id"].to_i) }
        ShadowUsers.resolve(records, authoritative: true)
        pending.each(&:reload)
      end
      ids = users.filter_map { |user| Integer(user.upstream_profile["avatar_id"], exception: false) }.uniq.first(100)
      known = UpstreamMirrorPost.public_catalog.current_identity.where(upstream_id: ids).where.not(md5: nil).pluck(:upstream_id)
      missing = ids - known
      if missing.any?
        records = Client.new.posts(tags: "status:any id:#{missing.join(',')}", limit: missing.size)
        UpstreamMirrorPost.ingest(records.select { |record| missing.include?(record["id"].to_i) })
      end
    rescue Client::Error => error
      Rails.logger.info("Avatar metadata deferred: #{error.class}")
      enqueue(users)
    end

    def path_for(user, fetch: false)
      profile = user.upstream_profile
      if user.upstream_profile_checked_at.nil? && fetch
        records = Client.new.users([user.upstream_id]).select { |entry| entry["id"].to_i == user.upstream_id }
        ShadowUsers.resolve(records, authoritative: true)
        profile = user.reload.upstream_profile
      end
      avatar_id = Integer(profile["avatar_id"], exception: false)
      return unless avatar_id&.positive?
      row = UpstreamMirrorPost.public_catalog.current_identity.find_by(upstream_id: avatar_id)
      if fetch && (row.nil? || row.md5.blank?)
        data = Client.new.post(avatar_id)
        row = UpstreamMirrorPost.ingest([data]).first
      end
      return unless row && row.md5.present?
      return if row.upstream_state != "available" || (CurrentUser.safe_mode? && row.rating != "s")
      return if CurrentUser.user.is_logged_out? && (row.hidden_from_guests? || row.native_post&.loginblocked?)
      version = Digest::MD5.hexdigest([user.upstream_id, avatar_id, row.md5, profile["updated_at"]].join(":"))
      relative = File.join("public", "avatars", "#{version}-avatar_preview.jpg")
      storage = Storage.new
      cached = storage.paths.map { |root| File.join(root, relative) }.find { |path| File.file?(path) && File.size?(path) }
      return cached if cached

      if profile["has_cropped_avatar"] && fetch
        begin
          storage.allocate(5.megabytes) do |root, budget|
            path = File.join(root, relative)
            FileUtils.mkdir_p(File.dirname(path))
            Tempfile.create(".avatar-", File.dirname(path), binmode: true) do |file|
              Client.new.avatar(user.upstream_id) do |response|
                raise Client::Unavailable, "头像格式不正确。" unless response["Content-Type"].to_s.start_with?("image/jpeg")
                response.read_body do |chunk|
                  raise Client::Unavailable, "头像过大。" if file.size + chunk.bytesize > [budget, 5.megabytes].min
                  file.write(chunk)
                end
              end
              file.rewind
              raise Client::Unavailable, "头像内容无效。" unless file.read(2) == "\xFF\xD8".b
              file.close
              File.rename(file.path, path)
            end
            cached = path
          end
          return cached
        rescue Client::Error
          # A stale crop can disappear before the public profile is updated.
        end
      end
      cache = MediaCache.new(row)
      cache.local_path(:preview) || (cache.fetch_preview! if fetch)
    end
  end
end
