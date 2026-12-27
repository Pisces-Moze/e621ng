# frozen_string_literal: true

require "sidekiq/api"

module Staff
  class UpstreamMirrorSettingsController < ApplicationController
    SYNC_JOBS = {
      "UpstreamMirrorRebalanceJob" => "低空间原件转存",
      "UpstreamMirrorMaintenanceJob" => "数据库自动维护",
      "UpstreamMirrorSyncJob" => "作品与标签同步",
      "UpstreamMirrorDashboardSnapshotJob" => "更新面板统计",
      "UpstreamMirrorCatalogJob" => "写入本站目录与安排缓存重试",
      "UpstreamMirrorCommunityScheduleJob" => "社区与资料同步",
      "UpstreamMirrorCommunityJob" => "社区资料同步",
      "UpstreamMirrorCommentsJob" => "作品评论同步",
      "UpstreamMirrorRemovalReasonsJob" => "上游删除原因同步",
      "UpstreamMirrorPostStatusJob" => "上游失联作品复查",
      "UpstreamMirrorMediaScanJob" => "媒体巡检",
      "UpstreamMirrorCacheJob" => "媒体缓存",
      "UpstreamMirrorIdleCacheJob" => "空闲媒体缓存"
    }.freeze

    before_action :admin_only
    before_action :requires_reauthentication
    before_action :load_settings
    layout "mirror_admin"

    def show
      @snapshot = Rails.cache.read(UpstreamMirrorDashboardSnapshotJob::CACHE_KEY)
      UpstreamMirrorDashboardSnapshotJob.perform_async if @snapshot.nil? && UpstreamMirror::Client.enabled?
      @pauses = %i[api media].index_with { |channel| UpstreamMirror::Client.pause_remaining(channel) }
      @recent_errors = @snapshot&.fetch(:recent_errors, []) || []
      @storage = UpstreamMirror::Storage.new(@settings)
      @maintenance = Rails.cache.read(UpstreamMirrorMaintenanceJob::CACHE_KEY)
      @placements = @storage.candidates
      @active_sync_jobs = active_sync_jobs
    end

    def update
      if params[:disconnect] == "1"
        @settings.update!(username: nil, encrypted_credentials: nil)
        redirect_to staff_upstream_mirror_settings_path, notice: "已断开上游账号。"
      else
        username = params[:upstream_username].to_s.strip
        upstream_api_key = params[:upstream_api_key].to_s.strip
        if username.blank? || upstream_api_key.blank?
          return redirect_to staff_upstream_mirror_settings_path, alert: "请填写上游用户名和 API Key。"
        end

        @settings.connect!(username, upstream_api_key)
        redirect_to staff_upstream_mirror_settings_path, notice: "上游账号已连接。"
      end
    rescue UpstreamMirror::Client::Error => error
      redirect_to staff_upstream_mirror_settings_path, alert: error.message
    end

    def sync
      return redirect_to staff_upstream_mirror_settings_path, alert: "请先配置上游 User-Agent。" unless UpstreamMirror::Client.enabled?

      UpstreamMirrorSyncJob.perform_async(true)
      UpstreamMirrorCatalogJob.perform_async
      UpstreamMirrorCommunityScheduleJob.perform_async(true)
      UpstreamMirrorMediaScanJob.perform_async(true)
      UpstreamMirrorRemovalReasonsJob.perform_async(true)
      UpstreamMirrorPostStatusJob.perform_async(true)
      redirect_to staff_upstream_mirror_settings_path, notice: "已安排同步。"
    end

    def sync_controls
      entries = UpstreamMirrorSetting::SYNC_STREAMS
      keys = entries.keys.flat_map { |kind| [kind, "#{kind}_interval", "#{kind}_rescan"] }
      values = params.require(:sync_controls).permit(*keys)
      limits = entries.each_with_object({}) do |(kind, (_, max)), settings|
        settings[kind] = Integer(values.fetch(kind, @settings.sync_limit(kind)).to_s, 10).clamp(0, max)
        settings["#{kind}_interval"] = Integer(values.fetch("#{kind}_interval", @settings.sync_interval(kind)).to_s, 10).clamp(1, 1_440)
        settings["#{kind}_rescan"] = Integer(values.fetch("#{kind}_rescan", @settings.sync_rescan_days(kind)).to_s, 10).clamp(0, 365)
      end
      @settings.update!(sync_controls: limits)
      redirect_to staff_upstream_mirror_settings_path, notice: "已保存同步速率。"
    rescue ArgumentError
      redirect_to staff_upstream_mirror_settings_path, alert: "同步速率需要填写整数。"
    end

    def cache_policy
      policy = params.require(:cache_policy).permit(:idle_after_minutes, :idle_interval_minutes, :idle_batch,
                                                    :idle_concurrency, :idle_window_start, :idle_window_end)
      if @settings.update(policy)
        redirect_to staff_upstream_mirror_settings_path, notice: "已保存空闲缓存策略。"
      else
        redirect_to staff_upstream_mirror_settings_path, alert: @settings.errors.full_messages.to_sentence
      end
    end

    def object_storage
      if params[:pause_objects] == "1"
        @settings.with_lock do
          @settings.update!(object_store: @settings.object_store.merge("enabled" => false)) if @settings.object_store.present?
        end
        return redirect_to staff_upstream_mirror_settings_path, notice: "已暂停对象写入，已有文件继续可读。"
      end

      options = params.require(:object_store).permit(:endpoint, :region, :bucket, :access_key, :secret_key, :quota_gib, :enabled, :rebalance)
      @settings.configure_objects!(options.to_h)
      redirect_to staff_upstream_mirror_settings_path, notice: "连接验证成功，已保存对象存储配置。"
    rescue ArgumentError, UpstreamMirror::Client::Error => error
      redirect_to staff_upstream_mirror_settings_path, alert: error.message
    end

    def database_maintenance
      @settings.update!(database_maintenance: params[:enabled] == "1")
      UpstreamMirrorMaintenanceJob.perform_async
      redirect_to staff_upstream_mirror_settings_path, notice: "已保存维护策略，已安排后台检查。"
    end

    def cache_storage
      @settings.with_lock do
        mounts = parse_mounts(params[:cache_mounts].to_s)
        old_mounts = UpstreamMirror::Storage.new(@settings).mounts
        removed = old_mounts.reject { |mount| mounts.any? { |row| row["path"] == mount["path"] } }
        @settings.update!(cache_mounts: mounts + removed.map { |mount| mount.merge("enabled" => false) })
      end
      redirect_to staff_upstream_mirror_settings_path, notice: "已保存缓存盘分配策略。"
    rescue ArgumentError => error
      redirect_to staff_upstream_mirror_settings_path, alert: error.message
    end

    private

    def active_sync_jobs
      Sidekiq::WorkSet.new.filter_map do |_process, _thread, work|
        label = SYNC_JOBS[work.job.klass]
        next unless label

        started_at = work.run_at.in_time_zone(UpstreamMirrorSetting::CACHE_TIME_ZONE)
        { name: label, started_at: started_at }
      end.sort_by { |job| job.fetch(:started_at) }
    rescue RedisClient::Error
      nil
    end

    def parse_mounts(text)
      mounts = text.lines.map(&:strip).reject(&:empty?).map do |line|
        fields = line.split("|", 4).map(&:strip)
        fields.shift if fields.size == 4 && fields.first.match?(/\A\d+\z/)
        reserve, mode, path = fields
        unless reserve&.match?(/\A\d{1,6}\z/) && %w[写入 只读].include?(mode) && path && UpstreamMirror::Storage.valid_path?(path)
          raise ArgumentError, "每行请填写「保留 GiB | 写入或只读 | 容器绝对路径」。"
        end
        { "reserve_gib" => reserve.to_i, "enabled" => mode == "写入", "path" => path }
      end
      raise ArgumentError, "同一路径只能配置一次。" unless mounts.pluck("path").uniq.size == mounts.size

      mounts
    end

    def load_settings
      @settings = UpstreamMirrorSetting.current
    end
  end
end
