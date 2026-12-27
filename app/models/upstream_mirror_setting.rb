# frozen_string_literal: true

class UpstreamMirrorSetting < ApplicationRecord
  VISIT_KEY = "upstream_mirror:last_visit_at"
  CACHE_TIME_ZONE = "Asia/Shanghai"
  SYNC_STREAMS = {
    "posts" => ["作品", 320], "tags" => ["标签", 100], "comments" => ["评论", 100],
    "forum_topics" => ["论坛主题", 100], "forum_posts" => ["论坛回复", 100], "blips" => ["动态", 100],
    "users" => ["影子账号资料", 100], "wiki_pages" => ["维基", 100], "help" => ["帮助", 10],
    "artists" => ["作者资料", 100], "pools" => ["图集", 100], "notes" => ["图注", 100],
    "tag_aliases" => ["标签别名", 100], "tag_implications" => ["标签关联", 100],
    "post_versions" => ["作品编辑历史", 100], "wiki_page_versions" => ["维基编辑历史", 100],
    "media_scan" => ["媒体巡检", 30], "media_retry" => ["媒体缓存重试", 20],
    "sample_backfill" => ["850px 样图补齐", 8],
    "post_removal_reasons" => ["上游删除原因", 10], "post_status_recheck" => ["上游失联作品复查", 20]
  }.freeze
  SYNC_DEFAULT_LIMITS = { "help" => 3, "post_versions" => 30, "wiki_page_versions" => 30, "media_scan" => 4, "media_retry" => 6,
                          "sample_backfill" => 2, "post_removal_reasons" => 3, "post_status_recheck" => 4 }.freeze
  SYNC_DEFAULT_INTERVALS = { "help" => 5, "post_versions" => 4, "wiki_page_versions" => 4, "post_status_recheck" => 3 }.freeze

  validates :idle_after_minutes, :idle_interval_minutes, numericality: { only_integer: true, in: 1..1440 }
  validates :idle_batch, numericality: { only_integer: true, in: 0..10 }, allow_nil: true
  validates :idle_concurrency, numericality: { only_integer: true, in: 1..4 }
  validates :idle_window_start, :idle_window_end, format: { with: /\A(?:[01]\d|2[0-3]):[0-5]\d\z/, message: "需要使用 HH:MM 格式" }, allow_blank: true
  validate :complete_idle_window

  def self.current
    find_by(id: 1) || create_or_find_by!(id: 1)
  end

  def credentials
    return unless encrypted_credentials

    encryptor.decrypt_and_verify(encrypted_credentials, purpose: "upstream_mirror")
  end

  def connect!(username, api_key)
    credentials = [username, api_key]
    UpstreamMirror::Client.new(credentials: credentials).verify_credentials!
    update!(username: username, encrypted_credentials: encryptor.encrypt_and_sign(credentials, purpose: "upstream_mirror"))
  end

  def object_credentials
    encryptor.decrypt_and_verify(object_store.fetch("credentials"), purpose: "mirror_s3")
  end

  def configure_objects!(options)
    config = UpstreamMirror::ObjectStore.configuration(options, object_store)
    keys = options.values_at("access_key", "secret_key").map { |value| value.to_s.strip }
    if keys.all?(&:present?)
      config["credentials"] = encryptor.encrypt_and_sign(keys, purpose: "mirror_s3")
    elsif keys.any?(&:present?) || config["endpoint"] != object_store["endpoint"] || object_store.empty?
      raise ArgumentError, "请同时填写访问密钥和私密密钥。"
    else
      config["credentials"] = object_store.fetch("credentials")
    end
    candidate = dup
    candidate.object_store = config
    UpstreamMirror::ObjectStore.new(candidate).verify!
    with_lock do
      if object_store.present? && UpstreamMirror::ObjectStore.location(config) != UpstreamMirror::ObjectStore.location(object_store)
        raise ArgumentError, "请使用原存储桶和端点，以便继续读取已存对象。"
      end
      update!(object_store: config)
    end
  end

  def account_scope
    username.to_s.downcase
  end

  def self.record_mirror_visit!
    Sidekiq.redis { |redis| redis.call("SET", VISIT_KEY, Time.current.to_i, "EX", 25.hours.to_i) }
  end

  def idle_batch_size
    idle_batch || ENV.fetch("UPSTREAM_MIRROR_IDLE_BATCH", "2").to_i.clamp(0, 10)
  end

  def sync_limit(stream)
    max = SYNC_STREAMS.fetch(stream).last
    sync_controls.fetch(stream, SYNC_DEFAULT_LIMITS.fetch(stream, max)).to_i.clamp(0, max)
  end

  def sync_interval(stream)
    sync_controls.fetch("#{stream}_interval", SYNC_DEFAULT_INTERVALS.fetch(stream, 1)).to_i.clamp(1, 1_440)
  end

  def sync_rescan_days(stream)
    default = 1
    sync_controls.fetch("#{stream}_rescan", default).to_i.clamp(0, 365)
  end

  def sync_due?(stream, force: false)
    return false if sync_limit(stream).zero?
    return true if force

    last = sync_progress.dig(stream, "last_attempt")
    last.blank? || Time.iso8601(last) <= sync_interval(stream).minutes.ago
  end

  def sync_rescan_due?(stream, completed_at)
    days = sync_rescan_days(stream)
    days.positive? && completed_at.present? && Time.iso8601(completed_at) <= days.days.ago
  end

  def update_sync_progress!(stream, state)
    with_lock { update!(sync_progress: sync_progress.merge(stream => state)) }
  end

  def idle_cache_allowed?(now: Time.current)
    return false if idle_batch_size.zero? || !inside_idle_window?(now)

    last_visit = Sidekiq.redis { |redis| redis.call("GET", VISIT_KEY) }
    (last_visit.nil? || now.to_i - last_visit.to_i >= idle_after_minutes.minutes) &&
      UpstreamMirror::Client.pause_remaining(:media).zero?
  end

  private

  def complete_idle_window
    return if idle_window_start.present? == idle_window_end.present?

    errors.add(:base, "请同时填写开始和结束时间，或同时留空。")
  end

  def inside_idle_window?(now)
    return true if idle_window_start.blank? || idle_window_start == idle_window_end

    clock = now.in_time_zone(CACHE_TIME_ZONE).strftime("%H:%M")
    if idle_window_start < idle_window_end
      clock >= idle_window_start && clock < idle_window_end
    else
      clock >= idle_window_start || clock < idle_window_end
    end
  end

  def encryptor
    cipher = "aes-256-gcm"
    key = Rails.application.key_generator.generate_key("upstream-mirror-credentials", ActiveSupport::MessageEncryptor.key_len(cipher))
    ActiveSupport::MessageEncryptor.new(key, cipher: cipher, serializer: JSON)
  end
end
