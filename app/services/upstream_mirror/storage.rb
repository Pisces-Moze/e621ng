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
      @mounts = Array(settings&.cache_mounts).dup
      unless @mounts.any? { |mount| mount["path"] == self.class.default_path }
        @mounts << { "path" => self.class.default_path, "priority" => 100, "reserve_gib" => 0, "enabled" => true }
      end
      @mounts.sort_by! { |mount| [mount.fetch("priority"), mount.fetch("path")] }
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

    def allocate(bytes)
      FileUtils.mkdir_p(self.class.default_path)
      mounts.each do |mount|
        next unless mount["enabled"]

        path = mount.fetch("path")
        next unless available_directory?(path)

        reservation = reserve(path, mount.fetch("reserve_gib") * GIB, bytes)
        next unless reservation

        file, budget = reservation
        begin
          return yield(path, budget)
        ensure
          file.close!
        end
      end

      raise Client::Unavailable, "没有可写且满足保留空间要求的缓存盘。"
    end

    private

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
      directory = File.join(self.class.default_path, ".reservations", File.stat(path).dev.to_s)
      FileUtils.mkdir_p(directory)
      File.open(File.join(directory, "lock"), File::CREAT | File::RDWR, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        free = space(path)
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
