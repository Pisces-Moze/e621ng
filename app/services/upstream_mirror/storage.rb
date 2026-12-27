# frozen_string_literal: true

require "fileutils"
require "find"
require "open3"
require "tempfile"

module UpstreamMirror
  class Storage
    GIB = 1.gigabyte
    MEDIA_KIND = {
      "original" => :originals,
      "preview" => :thumbnails,
      "avatar_preview" => :thumbnails,
      "generated_preview" => :thumbnails,
      "sample" => :samples,
      "sample_webp" => :samples,
    }.freeze
    MEDIA_FILENAME = /\A[a-f0-9]{32}-(original|preview|avatar_preview|generated_preview|sample|sample_webp)\.[a-z0-9]+\z/

    def self.default_path
      ENV["UPSTREAM_MIRROR_STORAGE"].presence || Rails.root.join("storage", "upstream_mirror").to_s
    end

    def self.mount_base
      ENV.fetch("UPSTREAM_MIRROR_MOUNT_BASE", "/cache-mounts")
    end

    def self.valid_path?(path)
      return true if path == default_path

      path.is_a?(String) && path.start_with?("/") && !path.include?("\0") &&
        File.expand_path(path) == path
    end

    def initialize(settings = UpstreamMirrorSetting.find_by(id: 1))
      @settings = settings
      @mounts = Array(settings&.cache_mounts).map { |mount| mount.except("priority") }
      unless @mounts.any? { |mount| mount["path"] == self.class.default_path }
        @mounts << { "path" => self.class.default_path, "reserve_gib" => 0, "enabled" => true }
      end
      @mounts.sort_by! { |mount| mount.fetch("path") }
    end

    attr_reader :mounts

    def paths
      mounts.pluck("path")
    end

    def space(path)
      return unless available_directory?(path)

      output, result = Open3.capture2("df", "-Pk", path)
      return unless result.success?

      _, total, _, available = output.lines.last.split
      { total: Integer(total) * 1024, available: Integer(available) * 1024 }
    rescue ArgumentError, TypeError, SystemCallError
      nil
    end

    def cache_usage(path)
      Rails.cache.fetch(["mirror-cache-usage", path], expires_in: 10.minutes, race_condition_ttl: 15.seconds, skip_nil: true) do
        directories = Dir.children(path).select { |name| name == "public" || name.match?(/\A[a-f0-9]{64}\z/) }
                         .map { |name| File.join(path, name) }.select { |directory| File.directory?(directory) }
        totals = { originals: 0, thumbnails: 0, samples: 0 }
        next totals if directories.empty?

        device = File.stat(path).dev
        Find.find(*directories) do |entry|
          stat = File.lstat(entry)
          Find.prune if stat.dev != device
          next unless stat.file?

          kind = File.basename(entry)[MEDIA_FILENAME, 1]
          totals[MEDIA_KIND.fetch(kind)] += stat.blocks * 512 if kind
        rescue Errno::ENOENT
          next
        end
        totals
      end
    rescue SystemCallError
      nil
    end

    def object_store
      return unless @settings.is_a?(UpstreamMirrorSetting) && @settings.object_store.present?
      @object_store ||= ObjectStore.new(@settings)
    end

    def find(relative, expected_size = nil)
      return unless relative
      local = paths.lazy.map { |root| File.join(root, relative) }.find do |path|
        File.file?(path) && File.size?(path) && (!expected_size || File.size(path) == expected_size)
      end
      local || object_store&.find(relative, expected_size)
    end

    def disks
      rows = volumes.map do |_, group|
        roots = group.pluck("path")
        free = space(roots.first)
        totals = roots.map { |path| cache_usage(path) } if free
        usage = totals.reduce({}) { |sum, part| sum.merge(part) { |_, a, b| a + b } } if totals && totals.all?
        [roots.join(" · "), free, usage]
      end
      rows << ["对象存储 · 本站配额", object_store.space, object_store.usage] if object_store
      rows
    end

    # Fast-changing free space drives placement. A device with multiple bind mounts
    # gets one ticket, and its highest reserve applies to every path.
    def candidates(bytes = nil, kind: :original)
      entries = volumes.filter_map do |device, group|
        next unless device.is_a?(Integer)
        targets = group.select { |mount| mount["enabled"] && available_directory?(mount["path"]) }
        next if targets.empty?
        path = targets.sample.fetch("path")
        free = space(path)
        next unless free
        floor = group.pluck("reserve_gib").max * GIB
        candidate(targets.pluck("path"), path, free, floor, bytes)
      end
      if object_store&.enabled?
        remote = candidate(["s3"], nil, object_store.space, 0, bytes)
        if remote
          remote[:score] *= kind == :original ? 0.6 : 0.03
          entries << remote
        end
      end
      entries
    end

    def allocate(bytes, kind: :original, local_only: false)
      FileUtils.mkdir_p(self.class.default_path)
      options = candidates(bytes, kind: kind)
      options.reject! { |row| !row[:path] } if local_only
      options.sort_by do |row|
        prefer_cos = %i[sample sample_webp].include?(kind) && !row[:path]
        prefer_cos ? -1 : -Math.log(1.0 - rand) / row[:score]
      end.each do |row|
        path = row[:path]
        if path
          reservation = reserve(path, row[:floor], bytes)
        else
          reservation = reserve(nil, 0, bytes || 512.megabytes)
        end
        next unless reservation

        stage = nil
        file, budget = reservation
        begin
          return yield(path, budget) if path
          stage = reserve(self.class.default_path, 2 * GIB, budget)
          next unless stage
          return yield(nil, budget)
        ensure
          stage&.first&.close!
          file.close!
        end
      end

      raise Client::Unavailable, "无可用缓存空间，请检查磁盘保留量、对象存储配额或连接。"
    end

    def write(relative, bytes, kind:, after_store: nil)
      allocate(bytes, kind: kind) do |root, budget|
        directory = root ? File.dirname(File.join(root, relative)) : staging_directory
        FileUtils.mkdir_p(directory)
        Tempfile.create(".incoming-", directory, binmode: true) do |file|
          yield(file, budget)
          file.flush
          raise Client::Unavailable, "文件大小超出预留空间。" unless file.size.between?(1, budget)
          destination = File.join(root, relative) if root
          result = root ? File.rename(file.path, destination) : upload_or_fallback(relative, file)
          after_store&.call(destination || file.path)
          result
        end
      end
    end

    # A generated sample already has a local file. Don't stage another copy.
    def upload_sample!(relative, file)
      return if object_store.find(relative)

      reservation = reserve(nil, 0, file.size)
      raise Client::Unavailable, "样图上传暂不可用或对象存储配额不足。" unless reservation

      object_store.prime(object_store.upload!(relative, file), file)
    ensure
      reservation&.first&.close!
    end

    def pressured_paths
      volumes.flat_map do |device, group|
        next [] unless device.is_a?(Integer)
        free = space(group.first.fetch("path"))
        next [] unless free && free[:available] < group.pluck("reserve_gib").max * GIB + 2 * GIB

        group.select { |mount| mount["enabled"] }.pluck("path")
      end
    end

    # Existing originals are uploaded straight from their disk, without staging.
    def offload(path, post)
      return unless object_store&.enabled? && @settings.object_store["rebalance"]
      return unless post.cached_at && post.cached_at < 7.days.ago && !post.restricted? && post.upstream_state == "available" && post.archive_key.blank?
      return unless post.md5.to_s.match?(/\A[a-f0-9]{32}\z/) && post.file_ext.to_s.match?(/\A[a-z0-9]+\z/)
      relative = "public/#{post.md5.first(2)}/#{post.md5}-original.#{post.file_ext}"
      return unless pressured_paths.any? { |root| path == File.join(root, relative) }
      return unless File.realpath(path) == path && post.file_size.to_i.positive?

      File.open(path, "rb") do |file|
        return unless file.flock(File::LOCK_EX | File::LOCK_NB)
        return unless file.size == post.file_size && Digest::MD5.file(path).hexdigest == post.md5
        asset = object_store.find(relative, file.size)
        unless asset
          reservation = reserve(nil, 0, file.size)
          return unless reservation
          asset = object_store.upload!(relative, file)
        end
        digest = Digest::SHA256.new
        object_store.read(asset, fresh: true) { |chunk| digest.update(chunk) }
        return unless File.identical?(file, path) && Digest::SHA256.file(path).hexdigest == digest.hexdigest
        MediaCache.new(post, storage: self).prewarm_samples(path)
        return unless @settings.reload.object_store.values_at("enabled", "rebalance") == [true, true]
        return unless post.media_identity_scope.where(upstream_state: "available", account_scope: "", archive_key: "").exists?
        return unless self.class.new(@settings).pressured_paths.any? { |root| path == File.join(root, relative) }

        return unless File.identical?(file, path) && object_store.find(relative, file.size)&.etag == asset.etag

        File.unlink(path)
        file.size
      ensure
        reservation&.first&.close!
      end
    rescue Errno::ENOENT
      nil
    end

    def with_file(asset)
      return yield(asset) unless asset.is_a?(ObjectStore::Asset)

      with_stage(asset.bytes) do
        Tempfile.create([".read-", File.extname(asset.key)], staging_directory, binmode: true) do |file|
          asset.store.read(asset) { |chunk| file.write(chunk) }
          file.flush
          yield(file.path)
        end
      end
    end

    def with_temporary_source(bytes, extension)
      with_stage(bytes) do
        Tempfile.create([".sample-source-", ".#{extension}"], staging_directory, binmode: true) do |file|
          yield file
        end
      end
    end

    private

    def upload_or_fallback(relative, file)
      asset = object_store.upload!(relative, file)
      object_store.prime(asset, file)
    rescue Client::Unavailable => error
      begin
        allocate(file.size, local_only: true) do |fallback, _|
          dest = File.join(fallback, relative)
          FileUtils.mkdir_p(File.dirname(dest))
          Tempfile.create(".fallback-", File.dirname(dest), binmode: true) do |copy|
            IO.copy_stream(file.path, copy)
            copy.flush
            File.rename(copy.path, dest)
          end
        end
      rescue Client::Unavailable
        raise error
      end
    end

    def volumes
      mounts.group_by do |mount|
        path = mount["path"]
        available_directory?(path) ? File.stat(path).dev : path
      rescue SystemCallError
        path
      end
    end

    def candidate(paths, path, free, floor, bytes)
      remaining = free[:available] - floor
      return unless remaining.positive?
      return if remaining < (bytes || 1)
      score = remaining.fdiv([free.fetch(:total, free[:available]), 1].max) * Math.sqrt(remaining)
      { paths: paths, path: path, score: score, floor: floor }
    end

    def staging_directory
      File.join(self.class.default_path, ".staging")
    end

    def with_stage(bytes)
      FileUtils.mkdir_p(staging_directory)
      reservation = reserve(self.class.default_path, 2 * GIB, bytes)
      raise Client::Unavailable, "临时空间不足。" unless reservation
      yield
    ensure
      reservation&.first&.close!
    end

    def available_directory?(path)
      File.directory?(path) && File.writable?(path) &&
        (path == self.class.default_path || (File.realpath(path) == path && mounted?(path)))
    rescue SystemCallError
      false
    end

    def mounted?(path)
      File.foreach("/proc/self/mountinfo").any? do |line|
        target = line.split(" ", 6)[4].gsub(/\\([0-7]{3})/) { [$1.to_i(8)].pack("C") }
        target == path
      end
    end

    def reserve(path, reserve_bytes, bytes)
      directory = File.join(self.class.default_path, ".reservations", path ? File.stat(path).dev.to_s : "objects")
      FileUtils.mkdir_p(directory)
      File.open(File.join(directory, "lock"), File::CREAT | File::RDWR, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        if path
          free = space(path)
        else
          @settings.reload
          return unless @settings.object_store["enabled"] && object_store.enabled?
          free = object_store.space
        end
        return unless free

        available = free.fetch(:available) - reserve_bytes - reserved_bytes(directory)
        budget = bytes || available
        return unless budget.positive? && budget <= available

        file = Tempfile.new(["download-", ".reserve"], directory)
        file.flock(File::LOCK_EX)
        file.write(budget.to_s)
        file.flush
        [file, budget]
      end
    rescue SystemCallError
      nil
    end

    def reserved_bytes(directory)
      Dir.glob(File.join(directory, "*.reserve")).sum do |path|
        File.open(path) do |file|
          if file.flock(File::LOCK_EX | File::LOCK_NB)
            File.unlink(path)
            0
          else
            file.read.to_i
          end
        end
      rescue Errno::ENOENT
        0
      end
    end
  end
end
