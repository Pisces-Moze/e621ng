# frozen_string_literal: true

require "net/http"
require "json"
require "time"

module UpstreamMirror
  class Client
    API = "https://e621.net"
    MEDIA_HOSTS = %w[e621.net static1.e621.net e926.net static1.e926.net].freeze
    CHANNELS = { api: 1_000, media: 2_000, preview: 750 }.freeze

    class Error < StandardError; end
    class Missing < Error; end
    class Unavailable < Error; end
    class Unauthorized < Error; end
    class Paused < Error; end

    def self.enabled?
      ENV["UPSTREAM_MIRROR_USER_AGENT"].present?
    end

    def self.media_url(value, md5: nil, original: false)
      uri = URI.parse(value.to_s)
      return unless uri.is_a?(URI::HTTPS) && MEDIA_HOSTS.include?(uri.host) && uri.port == 443
      return unless uri.userinfo.nil? && uri.path.match?(%r{\A/data/(?:preview/|sample/)?[a-f0-9]{2}/[a-f0-9]{2}/[a-f0-9]{32}\.[a-z0-9]+\z})
      return if original && uri.path.start_with?("/data/preview/", "/data/sample/")
      return if md5 && File.basename(uri.path, ".*") != md5

      uri.host = uri.host.sub(/e621\.net\z/, "e926.net")
      uri.to_s
    rescue URI::InvalidURIError
      nil
    end

    def self.pause_remaining(channel)
      Sidekiq.redis { |redis| redis.call("TTL", "upstream_mirror:pause:#{channel}") }.clamp(0, Float::INFINITY)
    end

    def initialize(credentials: nil, background: false)
      @credentials = credentials
      @background = background
    end

    def posts(tags: nil, page: nil, limit: 40)
      data = json("/posts.json", tags: tags, page: page, limit: limit)
      collection(data, "posts")
    end

    def post(id)
      data = json("/posts/#{Integer(id)}.json")
      record = data.fetch("post", data) if data.is_a?(Hash)
      return record if record.is_a?(Hash) && Integer(record["id"], exception: false) == Integer(id)

      raise Unavailable, "e621 返回的作品编号与请求不一致。"
    end

    def tags(page:, limit: 100)
      collection(json("/tags.json", page: page, limit: limit, "search[order]" => "id_desc", "search[hide_empty]" => "false"), "tags")
    end

    def community(kind, page: nil, limit: 100, order: nil)
      order ||= "id_desc" unless kind.end_with?("_versions")
      collection(json("/#{kind}.json", page: page, limit: limit, "search[order]" => order), kind)
    end

    def tag_aliases_by_id(ids)
      tag_relationships_by_id("tag_aliases", ids)
    end

    def tag_implications_by_id(ids)
      tag_relationships_by_id("tag_implications", ids)
    end

    def tag_relationships_by_id(kind, ids)
      collection(json("/#{kind}.json", limit: ids.size, "search[id]" => ids.join(",")), kind)
        .select { |row| ids.include?(Integer(row["id"], exception: false)) }
    end

    def users(ids)
      collection(json("/users.json", "search[id]" => ids.join(","), limit: ids.size), "users")
    end

    def help_pages
      collection(json("/help/list.json"), "help_pages")
    end

    def wiki_page(title)
      data = json("/wiki_pages/#{ERB::Util.url_encode(title)}.json")
      data.fetch("wiki_page", data)
    end

    def artist_tags(names)
      collection(json("/tags.json", limit: 100, "search[name]" => names.join(","), "search[category]" => "1"), "tags")
    end

    def tags_for_names(names)
      collection(json("/tags.json", limit: names.size, "search[name]" => names.join(",")), "tags")
    end

    # Notes only support id ordering upstream. A frozen update-time window plus
    # ID cursor catches edits to old IDs without relying on ignored sort options.
    def note_changes(since:, through:, page: nil, limit: 100)
      collection(json("/notes.json", "search[updated_at]" => "#{since}..#{through}",
                      "search[order]" => "id_desc", page: page, limit: limit), "notes")
    end

    def notes(post_id, page: nil, limit: 100)
      collection(json("/notes.json", "search[post_id]" => Integer(post_id), page: page, limit: limit), "notes")
    end

    def notes_for_posts(ids, page: nil, limit: 100)
      collection(json("/notes.json", "search[post_id]" => ids.map { |id| Integer(id) }.join(","),
                      "search[order]" => "id_desc", page: page, limit: limit), "notes")
    end

    def community_changes(kind, since:, through:, page: nil, limit: 100)
      collection(json("/#{kind}.json", "search[updated_at]" => "#{since}..#{through}",
                      "search[order]" => "id_desc", page: page, limit: limit), kind)
    end

    def comments(post_id, page: nil, limit: 100)
      collection(json("/comments.json", "search[post_id]" => Integer(post_id), page: page, limit: limit), "comments")
    end

    def post_flags(post_id)
      collection(json("/post_flags.json", "search[post_id]" => Integer(post_id), limit: 20), "post_flags")
    end

    def verify_credentials!
      posts(limit: 1)
    end

    def media(url, preview: false, &block)
      rewritten = self.class.media_url(url)
      raise Missing, "没有可用的 e926 媒体地址。" unless rewritten

      request(URI(rewritten), :media, rate_channel: preview ? :preview : :media, &block)
    end

    # The host and numeric source are server controlled; callers cannot supply a URL.
    def avatar(user_id, &block)
      request(URI("https://static1.e926.net/data/avatars/#{Integer(user_id)}.jpg"), :media,
              rate_channel: :preview, &block)
    end

    def probe_media(url, preview:, expected_type:)
      rewritten = self.class.media_url(url)
      raise Unavailable, "媒体地址与索引不一致。" unless rewritten

      request(URI(rewritten), :media, rate_channel: preview ? :preview : :media, method: Net::HTTP::Head) do |response|
        content_type = response["Content-Type"].to_s.split(";").first
        if content_type == "text/html" || (preview && content_type != expected_type) ||
           (response["Content-Length"].present? && response["Content-Length"].to_i.zero?)
          raise Unavailable, "e926 返回的媒体响应格式不正确。"
        end
      end
    end

    private

    def collection(data, key)
      result = data.is_a?(Hash) ? data[key] : data
      return result if result.is_a?(Array)

      raise Unavailable, "e621 返回了无法识别的列表。"
    end

    def json(path, **query)
      uri = URI("#{API}#{path}")
      query = query.compact
      uri.query = URI.encode_www_form(query) if query.any?
      request(uri, :api) { |response| JSON.parse(response.body) }
    rescue JSON::ParserError
      raise Unavailable, "e621 API 没有返回 JSON。"
    end

    def request(uri, channel, rate_channel: channel, method: Net::HTTP::Get)
      raise Unavailable, "请先配置 UPSTREAM_MIRROR_USER_AGENT。" unless self.class.enabled?

      reserve_request!(channel, rate_channel)
      message = method.new(uri)
      message["User-Agent"] = ENV.fetch("UPSTREAM_MIRROR_USER_AGENT")
      message["Accept"] = "application/json" if channel == :api
      message.basic_auth(*@credentials) if channel == :api && @credentials

      http = Net::HTTP.new(uri.host, uri.port, *proxy_arguments(channel))
      http.use_ssl = true
      http.open_timeout = 8
      http.read_timeout = 15
      http.max_retries = 0
      http.start do
        http.request(message) do |response|
          check_response!(response, channel)
          return yield(response)
        end
      end
    rescue Timeout::Error, IOError, EOFError, SocketError, SystemCallError, OpenSSL::SSL::SSLError, Net::HTTPFatalError
      raise Unavailable, channel == :api ? "无法连接 e621 API，请检查服务器网络或 API 代理。" : "无法直连 e926 媒体服务器。"
    end

    def proxy_arguments(channel)
      address = ENV["UPSTREAM_MIRROR_API_PROXY"].presence if channel == :api
      return [nil] unless address

      proxy = URI.parse(address)
      unless proxy.is_a?(URI::HTTP) && proxy.scheme == "http" && proxy.host.present?
        raise Unavailable, "e621 API 代理地址必须是 http://主机:端口。"
      end

      [proxy.host, proxy.port, proxy.user, proxy.password]
    rescue URI::InvalidURIError
      raise Unavailable, "e621 API 代理地址无效。"
    end

    def reserve_request!(channel, rate_channel)
      attempts = { api: 8, media: 16, preview: 40 }.fetch(rate_channel)
      attempts = 40 if rate_channel == :api && @background
      attempts.times do
        raise Paused, "上游请求处于冷却期，请稍后重试。" if self.class.pause_remaining(channel).positive?

        interval = CHANNELS.fetch(rate_channel)
        granted = Sidekiq.redis { |redis| redis.call("SET", "upstream_mirror:rate:#{rate_channel}", "1", "NX", "PX", interval) }
        return if granted

        sleep 0.15
      end
      raise Paused, "上游请求正忙，请稍后重试。"
    end

    def check_response!(response, channel)
      status = response.code.to_i
      if status == 429 || status == 503 || response["cf-mitigated"] == "challenge"
        wait = retry_seconds(response["Retry-After"])
        Sidekiq.redis { |redis| redis.call("SET", "upstream_mirror:pause:#{channel}", "1", "EX", wait) }
        raise Paused, "上游返回 HTTP #{status}，已暂停请求 #{wait} 秒。"
      end
      return if status == 200
      if channel == :api && [401, 403].include?(status)
        raise Unauthorized, @credentials ? "e621 拒绝了用户名、API Key 或该密钥的权限。" : "e621 拒绝匿名访问（HTTP #{status}）。"
      end
      raise Missing, "上游资源不可用（HTTP #{status}）。" if [404, 410].include?(status)

      raise Unavailable, "上游请求失败（HTTP #{status}）。"
    end

    def retry_seconds(value)
      return 300 if value.blank?
      return [value.to_i, 1].max if value.match?(/\A\d+\z/)

      [(Time.httpdate(value) - Time.now).ceil, 1].max
    rescue ArgumentError
      300
    end
  end
end
