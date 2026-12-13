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

    def initialize(post, storage: nil)
      @post = post
      @storage = storage
    end

    def local_path(kind)
      expected_size = @post.file_size if kind == :original && @post.file_size.to_i.positive?
      cached_path(relative_path(kind), expected_size: expected_size) ||
        (cached_path(relative_path(:generated_preview)) if kind == :preview)
    end

    def type(kind)
      TYPES.fetch(File.extname((local_path(kind) || relative_path(kind)).to_s).delete_prefix("."), "application/octet-stream")
    end

    def source_type(kind)
      TYPES.fetch(File.extname(URI(source(kind).to_s).path).delete_prefix("."), "application/octet-stream")
    end

    def source(kind)
      return if @post.md5.blank?

      url = kind == :preview ? @post.preview_url : @post.original_url
      Client.media_url(url, md5: @post.md5, original: kind == :original)
    end

    def cache_media!(kind, raise_errors: false)
      current = @post.upstream_state == "available" && @post.archive_key.blank?
      fallback = kind == :preview && (!current || !source(:preview) || @post.media_health.dig("preview", "state") == "missing")
      return unless (current && source(kind)) || (fallback && local_path(:original))

      prefix = kind == :preview ? "preview" : "media"
      if @post["#{prefix}_retry_at"]&.future?
        return cache_generated_preview!(raise_errors: raise_errors) if kind == :preview && local_path(:original)

        return
      end

      if fallback
        generate_preview!
      else
        copy!(kind)
      end
      report(kind, nil, 0, nil) if @post["#{prefix}_error"].present?
      local_path(kind)
    rescue Client::Error, SystemCallError, IOError => error
      if kind == :preview && !fallback && error.is_a?(Client::Error) && local_path(:original)
        return cache_generated_preview!(raise_errors: raise_errors)
      end

      record_error(kind, error, raise_errors)
    end

    def fetch_preview!
      cache_media!(:preview, raise_errors: true)
    end

    def fetch_sample!(kind)
      return unless SAMPLE_EXTENSIONS.include?(@post.file_ext)
      return unless @post.md5.present?

      cached = local_path(kind)
      return cached if cached

      original = local_path(:original)
      if original.nil? && @post.media_health.dig("original", "state") != "missing"
        original = cache_media!(:original, raise_errors: true)
      end
      return unless original

      verify_original!(original)
      dimensions = ImageSampler.oriented_dimensions(original)
      if ImageSampler.calc_dimensions_for_sample(*dimensions).first >= 1
        return
      end

      ImageSampler.sample(original, dimensions) => { jpg:, webp: }
      write_derivatives!(sample: jpg, sample_webp: webp)
      local_path(kind)
    rescue VipsCommand::Error, ExternalCommand::TimeoutError, SystemCallError, IOError, RuntimeError => error
      raise Client::Unavailable, "本地样图生成失败（#{error.class}）。"
    ensure
      jpg&.close!
      webp&.close!
    end

    private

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
      return local_path(:preview) if local_path(:preview)

      original = local_path(:original)
      return unless original

      verify_original!(original)
      ImageSampler.with_still_image(original, file_ext: @post.file_ext) do |still|
        ImageSampler.thumbnail(still, ImageSampler.oriented_dimensions(still)) => { jpg:, webp: }
        write_derivatives!(generated_preview: jpg)
      ensure
        jpg&.close!
        webp&.close!
      end
      @post.media_identity_scope.update_all(preview_cached_at: Time.current)
      local_path(:preview)
    rescue VipsCommand::Error, ExternalCommand::TimeoutError, RuntimeError => error
      raise Client::Unavailable, "本地缩略图生成失败（#{error.class}）。"
    end

    def verify_original!(path)
      return if Digest::MD5.file(path).hexdigest == @post.md5

      raise Client::Unavailable, "本地原件校验失败。"
    end

    def write_derivatives!(files)
      storage.allocate(files.values.sum(&:size)) do |root, _|
        files.each do |kind, source|
          path = File.join(root, relative_path(kind))
          FileUtils.mkdir_p(File.dirname(path))
          Tempfile.create(".derivative-", File.dirname(path), binmode: true) do |file|
            IO.copy_stream(source.path, file)
            file.close
            File.rename(file.path, path)
          end
        end
      end
    end

    def cached_path(relative, expected_size: nil)
      return unless relative

      storage.paths.lazy.map { |root| File.join(root, relative) }.find do |path|
        File.file?(path) && (!expected_size || File.size?(path) == expected_size)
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
      return unless @post.md5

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

    def copy!(kind)
      relative = relative_path(kind)
      return unless relative

      unless local_path(kind)
        bytes = kind == :preview ? MAX_PREVIEW_BYTES : @post.file_size
        storage.allocate(bytes) do |root, budget|
          path = File.join(root, relative)
          FileUtils.mkdir_p(File.dirname(path))
          Tempfile.create(".incoming-", File.dirname(path), binmode: true) do |file|
            download!(kind, file, budget)
            file.close
            File.rename(file.path, path)
          end
        end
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
