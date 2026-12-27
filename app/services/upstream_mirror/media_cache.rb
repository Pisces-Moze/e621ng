# frozen_string_literal: true

require "digest"
require "fileutils"
require "tempfile"

module UpstreamMirror
  class MediaCache
    TYPES = {
      "jpg" => "image/jpeg", "jpeg" => "image/jpeg", "png" => "image/png",
      "gif" => "image/gif", "webp" => "image/webp", "avif" => "image/avif",
      "webm" => "video/webm", "mp4" => "video/mp4"
    }.freeze
    MAX_PREVIEW_BYTES = 5.megabytes
    SAMPLE_EXTENSIONS = %w[jpg jpeg png webp avif].freeze
    SAMPLE_KINDS = %i[sample sample_webp].freeze
    Generated = Data.define(:data, :mime)

    def initialize(post, storage: nil)
      @post = post
      @storage = storage
    end

    def local_path(kind)
      asset = cached_asset(kind)
      asset if asset.is_a?(String)
    end

    def cached_asset(kind)
      expected_size = @post.file_size if kind == :original && @post.file_size.to_i.positive?
      storage.find(relative_path(kind), expected_size) ||
        (storage.find(relative_path(:generated_preview)) if kind == :preview)
    end

    def type(kind, asset = cached_asset(kind))
      path = asset.is_a?(ObjectStore::Asset) ? asset.key : asset
      TYPES.fetch(File.extname((path || relative_path(kind)).to_s).delete_prefix("."), "application/octet-stream")
    end

    def source_type(kind)
      TYPES.fetch(File.extname(URI(source(kind).to_s).path).delete_prefix("."), "application/octet-stream")
    end

    def source(kind)
      return if @post.md5.blank?

      url = kind == :preview ? @post.preview_url : @post.original_url
      Client.media_url(url, md5: @post.md5, original: kind == :original)
    end

    def cache_media!(kind, raise_errors: false, prewarm: true)
      current = @post.upstream_state == "available" && @post.archive_key.blank?
      fallback = kind == :preview && (!current || !source(:preview) || @post.media_health.dig("preview", "state") == "missing")
      return unless (current && source(kind)) || (fallback && cached_asset(:original))

      prefix = kind == :preview ? "preview" : "media"
      if @post["#{prefix}_retry_at"]&.future?
        return cache_generated_preview!(raise_errors: raise_errors) if kind == :preview && cached_asset(:original)

        return
      end

      if fallback
        generate_preview!
      else
        copy!(kind, prewarm: prewarm)
      end
      report(kind, nil, 0, nil) if @post["#{prefix}_error"].present?
      cached_asset(kind)
    rescue Client::Error, SystemCallError, IOError => error
      if kind == :preview && !fallback && error.is_a?(Client::Error) && cached_asset(:original)
        return cache_generated_preview!(raise_errors: raise_errors)
      end

      record_error(kind, error, raise_errors)
    end

    def fetch_preview!
      cache_media!(:preview, raise_errors: true)
    end

    def fetch_sample!(kind)
      return unless SAMPLE_KINDS.include?(kind) && SAMPLE_EXTENSIONS.include?(@post.file_ext) && relative_path(kind)

      cached = cached_asset(kind)
      return cached if cached
      pending = Rails.cache.read(pending_key(kind))
      return generated(kind, pending) if pending

      jpg = webp = result = nil
      with_sample_source do |path|
        verify_original!(path)
        dimensions = ImageSampler.oriented_dimensions(path)
        if ImageSampler.calc_dimensions_for_sample(*dimensions).first >= 1
          # Metadata may predate a dimension correction. Never upscale.
          pair = ImageSampler.gen_target_image(path, dimensions, dimensions.min)
        else
          pair = ImageSampler.sample(path, dimensions)
        end
        pair => { jpg:, webp: }
        files = { sample: jpg, sample_webp: webp }
        if storage.object_store && queue_samples(files)
          result = generated(kind, File.binread(files.fetch(kind).path))
        else
          begin
            write_derivatives!(files.slice(kind).merge(files.except(kind)))
          rescue Client::Unavailable
            result = generated(kind, File.binread(files.fetch(kind).path))
          end
        end
      end
      result || cached_asset(kind)
    rescue VipsCommand::Error, ExternalCommand::TimeoutError, SystemCallError, IOError, RuntimeError => error
      raise Client::Unavailable, "本地样图生成失败（#{error.class}）。"
    ensure
      jpg&.close!
      webp&.close!
    end

    # Called only after committing a verified original. A derivative failure
    # must never invalidate the original or trigger another upstream download.
    def prewarm_samples(path = nil)
      prepare_samples!(path)
    rescue StandardError => error
      Rails.logger.warn("Mirror sample post=#{@post.id} failed: #{error.class}")
      begin
        UpstreamMirrorSampleJob.perform_in(3.minutes, @post.id, @post.media_identity, true)
      rescue StandardError => queue_error
        Rails.logger.warn("Mirror sample retry post=#{@post.id} deferred: #{queue_error.class}")
      end
      :failed
    end

    def prepare_samples!(path = nil)
      return unless SAMPLE_EXTENSIONS.include?(@post.file_ext) && relative_path(:sample)
      return unless storage.object_store&.enabled?
      native = @post.native_post
      return if @post.native_post_id && !(native && native.md5 == @post.md5 && native.has_sample?)
      missing = SAMPLE_KINDS.reject { |kind| storage.object_store.find(relative_path(kind)) }
      return if missing.empty? || !@post.media_identity_scope.exists?

      if path
        generate_samples!(path, missing)
      elsif (original = cached_asset(:original))
        storage.with_file(original) do |source|
          verify_original!(source)
          generate_samples!(source, missing)
        end
      end
    end

    def persist_samples!
      SAMPLE_KINDS.each do |kind|
        key = pending_key(kind)
        data = Rails.cache.read(key)
        next unless data

        unless cached_asset(kind)
          storage.write(relative_path(kind), data.bytesize, kind: kind) { |file, _| file.write(data) }
        end
        Rails.cache.delete(key)
      end
    end

    private

    def generate_samples!(path, missing)
      return if @post.file_ext == "png" && ApngInspector.is_animated?(path)
      return if @post.file_ext == "webp" && WebpInspector.is_animated?(path)

      dimensions = ImageSampler.oriented_dimensions(path)
      return if ImageSampler.calc_dimensions_for_sample(*dimensions).first >= 1

      pair = ImageSampler.sample(path, dimensions)
      files = { sample: pair.fetch(:jpg), sample_webp: pair.fetch(:webp) }
      return unless @post.media_identity_scope.exists?

      missing.each do |kind|
        storage.upload_sample!(relative_path(kind), files.fetch(kind))
      end
      :uploaded
    ensure
      pair&.each_value(&:close!)
    end

    def pending_key(kind)
      ["mirror-sample-v1", relative_path(kind)]
    end

    def generated(kind, data)
      Generated.new(data, kind == :sample_webp ? "image/webp" : "image/jpeg")
    end

    def queue_samples(files)
      return false unless files.values.all? { |file| file.size <= 768.kilobytes }
      saved = files.all? do |kind, file|
        Rails.cache.write(pending_key(kind), File.binread(file.path), expires_in: 15.minutes, compress: false)
      end
      return false unless saved

      UpstreamMirrorSampleJob.perform_async(@post.id, @post.media_identity)
      true
    rescue RedisClient::Error
      false
    end

    def with_sample_source(&block)
      original = cached_asset(:original)
      return storage.with_file(original, &block) if original
      return unless @post.upstream_state == "available" && @post.archive_key.blank? && source(:original)
      return if @post.media_health.dig("original", "state") == "missing"

      waiting = @post.media_retry_at&.future?
      if waiting && !@post.media_error.to_s.match?(/空间|缓存盘|对象存储/)
        raise Client::Unavailable, "原件正在等待重试。"
      end
      bytes = @post.file_size.to_i
      if bytes.positive? && (waiting || storage.candidates(bytes).empty?)
        # Temporary workspace has a separate safety floor. Never let a
        # persistent-cache reservation failure turn into a missing image.
        return storage.with_temporary_source(bytes, @post.file_ext) do |file|
          download!(:original, file, bytes)
          file.flush
          yield file.path
        end
      end

      original = cache_media!(:original, raise_errors: true, prewarm: false)
      storage.with_file(original, &block) if original
    end

    def cache_generated_preview!(raise_errors:)
      path = generate_preview!
      report(:preview, nil, 0, nil)
      path
    rescue Client::Error, SystemCallError, IOError => error
      record_error(:preview, error, raise_errors)
    end

    def record_error(kind, error, raise_errors)
      prefix = kind == :preview ? "preview" : "media"
      attempts = @post["#{prefix}_attempts"] + 1
      period = error.is_a?(Client::Missing) ? 6.hours : UpstreamMirrorPost.retry_delay(attempts)
      delay = [period.to_i, Client.pause_remaining(:media)].max
      reason = error.is_a?(Client::Error) ? error.message : "写入缓存失败（#{error.class}）。"
      report(kind, reason, attempts, delay.seconds.from_now)
      raise (error.is_a?(Client::Error) ? error : Client::Unavailable.new(reason)) if raise_errors
    end

    def generate_preview!
      return cached_asset(:preview) if cached_asset(:preview)

      original = cached_asset(:original)
      return unless original

      storage.with_file(original) do |path|
        verify_original!(path)
        generate_still!(path)
      end
      @post.media_identity_scope.update_all(preview_cached_at: Time.current)
      cached_asset(:preview)
    rescue VipsCommand::Error, ExternalCommand::TimeoutError, RuntimeError => error
      raise Client::Unavailable, "本地缩略图生成失败（#{error.class}）。"
    end

    def generate_still!(path)
      ImageSampler.with_still_image(path, file_ext: @post.file_ext) do |still|
        ImageSampler.thumbnail(still, ImageSampler.oriented_dimensions(still)) => { jpg:, webp: }
        write_derivatives!(generated_preview: jpg)
      ensure
        jpg&.close!
        webp&.close!
      end
    end

    def verify_original!(path)
      return if Digest::MD5.file(path).hexdigest == @post.md5

      raise Client::Unavailable, "本地原件校验失败。"
    end

    def write_derivatives!(files)
      files.each do |kind, source|
        storage.write(relative_path(kind), source.size, kind: kind) { |file, _| IO.copy_stream(source.path, file) }
      end
    end

    def report(kind, reason, attempts, retry_at)
      prefix = kind == :preview ? "preview" : "media"
      @post.media_identity_scope.update_all(
        "#{prefix}_error" => reason, "#{prefix}_attempts" => attempts, "#{prefix}_retry_at" => retry_at
      )
    end

    def storage
      @storage ||= Storage.new
    end

    def relative_path(kind)
      return unless @post.md5.to_s.match?(/\A[a-f0-9]{32}\z/)

      extension = case kind
                  when :generated_preview, :sample then ".jpg"
                  when :sample_webp then ".webp"
                  when :preview then File.extname(URI(source(kind).to_s).path)
                  else ".#{@post.file_ext}"
                  end
      return unless extension.match?(/\A\.[a-z0-9]+\z/)

      namespace = @post.restricted? ? Digest::SHA256.hexdigest(@post.account_scope) : "public"
      File.join(namespace, @post.md5[0, 2],
                "#{@post.md5}-#{kind}#{extension}")
    end

    def copy!(kind, prewarm:)
      relative = relative_path(kind)
      return unless relative

      unless cached_asset(kind)
        bytes = kind == :preview ? MAX_PREVIEW_BYTES : @post.file_size
        callback = method(:prewarm_samples) if kind == :original && prewarm
        storage.write(relative, bytes, kind: kind, after_store: callback) { |file, budget| download!(kind, file, budget) }
      end
      column = kind == :preview ? :preview_cached_at : :cached_at
      @post.media_identity_scope.where(upstream_state: "available", column => nil).update_all(column => Time.current)
    end

    def download!(kind, file, budget)
      digest = Digest::MD5.new if kind == :original
      maximum = kind == :preview ? MAX_PREVIEW_BYTES : @post.file_size

      Client.new.media(source(kind), preview: kind == :preview) do |response|
        if kind == :preview && response["Content-Type"].to_s.split(";").first != source_type(kind)
          raise Client::Unavailable, "e926 返回的缩略图格式不正确。"
        end
        bytes = 0
        response.read_body do |chunk|
          bytes += chunk.bytesize
          raise Client::Unavailable, "e926 文件大小超过可用缓存空间或预期大小。" if bytes > budget

          digest&.update(chunk)
          file.write(chunk)
        end
      end
      if digest && (digest.hexdigest != @post.md5 || (maximum && file.size != maximum))
        raise Client::Unavailable, "e926 原件校验失败，与 e621 索引不一致。"
      end
      raise Client::Unavailable, "e926 返回了空文件。" if file.size.zero?
    end
  end
end
