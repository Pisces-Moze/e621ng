# frozen_string_literal: true

class UpstreamMirrorRebalanceJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 20.minutes.to_i

  CACHE_KEY = "mirror-rebalance-v1"

  def perform
    settings = UpstreamMirrorSetting.current
    return unless settings.object_store.values_at("enabled", "rebalance") == [true, true]

    storage = UpstreamMirror::Storage.new(settings)
    roots = storage.pressured_paths
    return report("磁盘余量充足") if roots.empty?
    return report("对象存储暂不可写") unless storage.object_store.enabled?

    cursor = Rails.cache.read("#{CACHE_KEY}-cursor").to_i
    rows = UpstreamMirrorPost.public_catalog.current_identity.where(upstream_state: "available")
      .where("id > ? AND id <= ? AND cached_at < ?", cursor, cursor + 50_000, 7.days.ago)
      .where(file_size: 1..128.megabytes).order(:id).limit(80)
      .select(:id, :native_post_id, :file_size, :file_ext, :cached_at, :upstream_state, *UpstreamMirrorPost::MEDIA_IDENTITY).to_a
    count = bytes = 0
    last = 0
    rows.each do |post|
      last = post.id
      next unless post.md5.to_s.match?(/\A[a-f0-9]{32}\z/) && post.file_ext.to_s.match?(/\A[a-z0-9]+\z/)
      path = roots.lazy.map { |root| File.join(root, "public", post.md5.first(2), "#{post.md5}-original.#{post.file_ext}") }.find { |file| File.file?(file) }
      next unless path
      moved = storage.offload(path, post)
      next unless moved
      count += 1
      bytes += moved
      break if count >= 4 || bytes >= 128.megabytes
    end
    last = cursor + 50_000 if rows.empty? && UpstreamMirrorPost.where("id > ?", cursor + 50_000).exists?
    Rails.cache.write("#{CACHE_KEY}-cursor", last, expires_in: 7.days)
    report("已校验转存 #{count} 件，释放 #{(bytes.to_f / 1.megabyte).round(1)} MiB")
  rescue UpstreamMirror::Client::Error, ActiveRecord::StatementInvalid, SystemCallError => e
    report("转存暂停（#{e.class.name.demodulize}），下轮重试")
  end

  private

  def report(result)
    Rails.cache.write(CACHE_KEY, { at: Time.current, result: result }, expires_in: 2.days)
  end
end
