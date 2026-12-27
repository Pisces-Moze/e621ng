# frozen_string_literal: true

require "aws-sdk-s3"
require "digest"

module UpstreamMirror
  class ObjectStore
    PREFIX = "e621-mirror/v1/"
    FAILURE_KEY = "mirror-s3-write-failure-v1"
    Asset = Data.define(:store, :key, :bytes, :etag)
    ERRORS = [Aws::Errors::ServiceError, Seahorse::Client::NetworkingError, Aws::Errors::MissingCredentialsError,
              ActiveSupport::MessageEncryptor::InvalidMessage, IOError, SystemCallError, Timeout::Error].freeze

    def self.location(config)
      config.values_at("endpoint", "bucket")
    end

    def self.configuration(options, previous)
      config = options.slice("endpoint", "region", "bucket").transform_values { |s| s.to_s.strip }
      uri = URI.parse(config["endpoint"].to_s)
      allowed = ENV.fetch("MIRROR_S3_HOSTS", "").split(",").map(&:strip)
      host = uri.hostname.to_s
      trusted = host.match?(/\A[a-z0-9.-]+\.(amazonaws\.com(?:\.cn)?|r2\.cloudflarestorage\.com|aliyuncs\.com|myqcloud\.com|backblazeb2\.com|digitaloceanspaces\.com|wasabisys\.com)\z/)
      unless uri.is_a?(URI::HTTPS) && !uri.userinfo && !uri.query && !uri.fragment && ["", "/"].include?(uri.path) &&
             ((trusted && uri.port == 443) || allowed.include?("#{host}:#{uri.port}"))
        raise ArgumentError, "请使用受信任的 HTTPS 端点，自建服务需在 MIRROR_S3_HOSTS 中允许 主机:端口。"
      end
      config["endpoint"] = uri.to_s.delete_suffix("/")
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
        client.put_object(bucket: bucket, key: key, body: token)
        response = client.get_object(bucket: bucket, key: key, range: "bytes=0-7")
        raise Client::Unavailable, "对象存储未能通过分段读写验证。" unless response.body.read == token.first(8)
      else
        client.head_object(bucket: bucket, key: key)
      end
      Rails.cache.delete(FAILURE_KEY)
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
      key = PREFIX + relative
      result = client.put_object(bucket: bucket, key: key, body: file, content_md5: checksum)
      head = client.head_object(bucket: bucket, key: key, if_match: result.etag)
      unless head.content_length == size && result.etag.present? && head.etag == result.etag
        raise Client::Unavailable, "对象存储写入校验失败。"
      end

      # Lock only for bookkeeping. No network requests inside the transaction.
      @settings.with_lock do
        previous = UpstreamMirrorObject.find_by(object_key: relative)
        usage = @settings.object_usage.dup
        usage[kind] = usage.fetch(kind, 0) + size - previous&.bytes.to_i
        UpstreamMirrorObject.upsert({ object_key: relative, bytes: size, etag: head.etag }, unique_by: :object_key)
        @settings.update_columns(object_usage: usage)
      end
      Asset.new(self, relative, size, head.etag)
    rescue *ERRORS, Client::Unavailable, ArgumentError => e
      Rails.cache.write(FAILURE_KEY, e.class.name.demodulize, expires_in: 2.minutes)
      raise Client::Unavailable, "对象存储暂不可写（#{e.class.name.demodulize}）。"
    end

    def read(asset, range: nil, &block)
      params = { bucket: bucket, key: PREFIX + asset.key, if_match: asset.etag }
      params[:range] = "bytes=#{range.begin}-#{range.end}" if range
      remaining = range ? range.size : asset.bytes
      client.get_object(**params) do |chunk|
        remaining -= chunk.bytesize
        raise Client::Unavailable, "对象长度异常。" if remaining.negative?
        block.call(chunk)
      end
      raise Client::Unavailable, "对象读取不完整。" unless remaining.zero?
    rescue *ERRORS => e
      raise Client::Unavailable, "对象暂时无法读取（#{e.class.name.demodulize}）。"
    end

    private

    def bucket
      @config.fetch("bucket")
    end

    def client
      @client ||= Aws::S3::Client.new(
        endpoint: @config.fetch("endpoint"), region: @config.fetch("region"),
        credentials: Aws::Credentials.new(*@settings.object_credentials), force_path_style: true,
        retry_limit: 1, http_open_timeout: 3, http_read_timeout: 15,
        request_checksum_calculation: "when_required", response_checksum_validation: "when_required"
      )
    end
  end
end
