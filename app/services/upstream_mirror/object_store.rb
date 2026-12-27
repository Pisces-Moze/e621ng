# frozen_string_literal: true

require "aws-sdk-s3"
require "digest"

module UpstreamMirror
  class ObjectStore
    PREFIX = "e621-mirror/v1/"
    FAILURE_KEY = "mirror-s3-write-failure-v1"
    COS_HOST = /\A(?:(?<bucket>[a-z0-9-]+)\.)?cos\.(?<region>[a-z0-9-]+)\.myqcloud\.com\z/
    Asset = Data.define(:store, :key, :bytes, :etag)
    HOT_LIMIT = 4.megabytes
    HOT = ActiveSupport::Cache::MemoryStore.new(size: 32.megabytes, expires_in: 10.minutes)
    ERRORS = [Aws::Errors::ServiceError, Seahorse::Client::NetworkingError, Aws::Errors::MissingCredentialsError,
              ActiveSupport::MessageEncryptor::InvalidMessage, IOError, SystemCallError, Timeout::Error].freeze

    def self.location(config)
      config.values_at("endpoint", "bucket")
    end

    def self.configuration(options, previous)
      config = options.slice("endpoint", "region", "bucket").transform_values { |s| s.to_s.strip }
      uri = URI.parse(config["endpoint"].to_s)
      allowed = ENV.fetch("MIRROR_S3_HOSTS", "").split(",").map(&:strip)
      host = uri.hostname.to_s.downcase
      trusted = host.match?(/\A[a-z0-9.-]+\.(amazonaws\.com(?:\.cn)?|r2\.cloudflarestorage\.com|aliyuncs\.com|myqcloud\.com|backblazeb2\.com|digitaloceanspaces\.com|wasabisys\.com)\z/)
      unless uri.is_a?(URI::HTTPS) && !uri.userinfo && !uri.query && !uri.fragment && ["", "/"].include?(uri.path) &&
             ((trusted && uri.port == 443) || allowed.include?("#{host}:#{uri.port}"))
        raise ArgumentError, "请使用受信任的 HTTPS 端点，自建服务需在 MIRROR_S3_HOSTS 中允许 主机:端口。"
      end
      config["endpoint"] = uri.to_s.delete_suffix("/")
      if (cos = COS_HOST.match(host)) && uri.port == 443
        unless config["bucket"].to_s.match?(/\A[a-z0-9][a-z0-9-]*-\d+\z/)
          raise ArgumentError, "请填写含 APPID 的 COS 完整桶名，例如 p621-1251234567。"
        end
        if cos[:bucket] && cos[:bucket] != config["bucket"]
          raise ArgumentError, "COS 端点中的桶名与填写的存储桶不一致。"
        end
        unless ["auto", cos[:region]].include?(config["region"].to_s.downcase)
          raise ArgumentError, "COS 端点对应的区域为 #{cos[:region]}，请核对存储桶所在区域。"
        end
        # The SDK adds the bucket to the host before signing. Never add it twice.
        config["endpoint"] = "https://cos.#{cos[:region]}.myqcloud.com"
        config["region"] = cos[:region]
      end
      unless config["region"].to_s.match?(/\A[a-z0-9-]{1,64}\z/) && config["bucket"].to_s.match?(/\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/)
        raise ArgumentError, "请检查区域和桶名称。"
      end
      quota = Integer(options["quota_gib"].to_s, 10, exception: false)
      raise ArgumentError, "请设置有效的本站配额（GiB）。" unless quota&.between?(1, 10_000_000)
      if previous.present? && location(config) != location(previous)
        raise ArgumentError, "不能直接更换已绑定的端点或桶。"
      end

      config.merge("quota_gib" => quota, "enabled" => options["enabled"] == "1", "rebalance" => options["rebalance"] == "1")
    rescue URI::InvalidURIError
      raise ArgumentError, "端点格式无效。"
    end

    def initialize(settings)
      @settings = settings
      @config = settings.object_store
    end

    def enabled?
      @config["enabled"] && !Rails.cache.read(FAILURE_KEY)
    end

    def space
      total = @settings.object_store.fetch("quota_gib").gigabytes
      { total: total, available: [total - @settings.object_usage.values.sum, 0].max }
    end

    def usage
      @settings.object_usage.symbolize_keys
    end

    def verify!
      key = "#{PREFIX}connection-check"
      token = SecureRandom.hex(16)
      if @config["enabled"]
        etag = put_verified!(key, token, token.bytesize, Digest::MD5.base64digest(token))
        response = client.get_object(bucket: bucket, key: key, if_match: etag, range: "bytes=0-7")
        raise Client::Unavailable, "对象存储未能通过分段读写验证。" unless response.body.read == token.first(8)
      else
        client.head_object(bucket: bucket, key: key)
      end
      Rails.cache.delete(FAILURE_KEY)
    rescue Aws::S3::Errors::SignatureDoesNotMatch => e
      stage = { put_object: "写入", head_object: "校验", get_object: "分段读取" }.fetch(e.context.operation_name, "连接")
      raise Client::Unavailable, "对象存储#{stage}签名不匹配（SignatureDoesNotMatch）。请核对区域 #{@config['region']} 及密钥 ID 和私密密钥是否配对，原配置未变。"
    rescue *ERRORS, ArgumentError => e
      raise Client::Unavailable, "对象存储连接验证失败（#{e.class.name.demodulize}），原配置未变。"
    end

    def find(relative, expected_size = nil)
      return unless relative
      row = UpstreamMirrorObject.find_by(object_key: relative)
      return unless row && (!expected_size || row.bytes == expected_size)

      Asset.new(self, relative, row.bytes, row.etag)
    end

    def upload!(relative, file)
      kind = Storage::MEDIA_KIND.fetch(File.basename(relative)[Storage::MEDIA_FILENAME, 1]).to_s
      size = file.size
      checksum = Digest::MD5.file(file.path).base64digest
      file.rewind
      etag = put_verified!(PREFIX + relative, file, size, checksum)

      # Lock only for bookkeeping. No network requests inside the transaction.
      @settings.with_lock do
        previous = UpstreamMirrorObject.find_by(object_key: relative)
        usage = @settings.object_usage.dup
        usage[kind] = usage.fetch(kind, 0) + size - previous&.bytes.to_i
        UpstreamMirrorObject.upsert({ object_key: relative, bytes: size, etag: etag }, unique_by: :object_key)
        @settings.update_columns(object_usage: usage)
      end
      Asset.new(self, relative, size, etag)
    rescue *ERRORS, Client::Unavailable, ArgumentError => e
      Rails.cache.write(FAILURE_KEY, e.class.name.demodulize, expires_in: 2.minutes)
      raise Client::Unavailable, "对象存储暂不可写（#{e.class.name.demodulize}）。"
    end

    # Only the regular media write path can prime the cache. Offload always
    # reads back the entire remote object independently before unlinking.
    def prime(asset, file)
      if asset.bytes <= HOT_LIMIT
        data = File.binread(file.path)
        HOT.write(hot_key(asset), data)
        # Sidekiq and the web workers don't share the process-local hot cache.
        Rails.cache.write(hot_key(asset), data, expires_in: 10.minutes, compress: false) if shared_sample?(asset)
      end
      asset
    end

    def read(asset, range: nil, fresh: false, &block)
      if !fresh && asset.bytes <= HOT_LIMIT
        key = hot_key(asset)
        if (data = HOT.read(key) || (shared_sample?(asset) && Rails.cache.read(key)))
          block.call(range ? data.byteslice(range) : data)
          return
        end
        buffer = +"".b unless range
      end
      params = { bucket: bucket, key: PREFIX + asset.key, if_match: asset.etag }
      params[:range] = "bytes=#{range.begin}-#{range.end}" if range
      remaining = range ? range.size : asset.bytes
      client.get_object(**params) do |chunk|
        remaining -= chunk.bytesize
        raise Client::Unavailable, "对象长度异常。" if remaining.negative?
        buffer << chunk if buffer
        block.call(chunk)
      end
      raise Client::Unavailable, "对象读取不完整。" unless remaining.zero?
      HOT.write(key, buffer) if buffer
    rescue *ERRORS => e
      raise Client::Unavailable, "对象暂时无法读取（#{e.class.name.demodulize}）。"
    end

    private

    def shared_sample?(asset)
      asset.bytes <= 768.kilobytes && asset.key.end_with?("-sample.jpg", "-sample_webp.webp")
    end

    def hot_key(asset)
      ["cos-v1", @config["endpoint"], bucket, asset.key, asset.etag, asset.bytes]
    end

    def put_verified!(key, body, size, checksum)
      result = client.put_object(bucket: bucket, key: key, body: body, content_md5: checksum)
      head = client.head_object(bucket: bucket, key: key, if_match: result.etag)
      unless head.content_length == size && result.etag.present? && head.etag == result.etag
        raise Client::Unavailable, "对象存储写入校验失败。"
      end

      head.etag
    end

    def bucket
      @config.fetch("bucket")
    end

    def client
      @client ||= Aws::S3::Client.new(
        endpoint: @config.fetch("endpoint"), region: @config.fetch("region"),
        credentials: Aws::Credentials.new(*@settings.object_credentials),
        force_path_style: !COS_HOST.match?(URI.parse(@config.fetch("endpoint")).hostname),
        retry_limit: 1, http_open_timeout: 3, http_read_timeout: 15,
        request_checksum_calculation: "when_required", response_checksum_validation: "when_required"
      )
    end
  end
end
