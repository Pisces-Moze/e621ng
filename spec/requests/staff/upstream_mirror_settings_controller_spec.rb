# frozen_string_literal: true

require "rails_helper"

RSpec.describe Staff::UpstreamMirrorSettingsController do
  before do
    sign_in_as create(:admin_user), reauthenticated: true
    Rails.cache.delete(UpstreamMirrorDashboardSnapshotJob::CACHE_KEY)
  end

  after { Rails.cache.delete(UpstreamMirrorDashboardSnapshotJob::CACHE_KEY) }

  it "renders the separate administrative layout on the dashboard and synchronization screens" do
    [staff_admin_dashboard_path, staff_upstream_mirror_settings_path].each do |path|
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('href="/mirror-admin.css"', "返回站点")
    end
  end

  it "renders a batch limit, interval and rescan period for every sync stream" do
    get staff_upstream_mirror_settings_path

    expect(response).to have_http_status(:ok)
    form = Nokogiri::HTML(response.body).at_css("form[action='#{sync_controls_staff_upstream_mirror_settings_path}']")
    UpstreamMirrorSetting::SYNC_STREAMS.each_key do |stream|
      [stream, "#{stream}_interval", "#{stream}_rescan"].each do |field|
        expect(form.at_css("input[name='sync_controls[#{field}]']")).to be_present
      end
    end
  end

  it "shows running mirror workers and actual catalog counts" do
    UpstreamMirrorTag.ingest([{ "id" => 10, "name" => "mirror_tag", "category" => 0 }])
    UpstreamMirror::NativeCatalog.sync_tags
    UpstreamMirrorTag.ingest([{ "id" => 11, "name" => "waiting_tag", "category" => 0 }])
    native_post = CurrentUser.scoped(create(:user)) { create(:post) }
    UpstreamMirrorPost.ingest([{ "id" => 19, "tags" => [] }]).first.update!(native_post_id: native_post.id)
    sync_work = instance_double(Sidekiq::Work, run_at: 2.minutes.ago, job: instance_double(Sidekiq::JobRecord, klass: "UpstreamMirrorSyncJob"))
    other_work = instance_double(Sidekiq::Work, job: instance_double(Sidekiq::JobRecord, klass: "UploadProcessingJob"))
    allow(Sidekiq::WorkSet).to receive(:new).and_return([["worker", "sync", sync_work], ["worker", "other", other_work]])
    UpstreamMirrorDashboardSnapshotJob.new.perform

    get staff_upstream_mirror_settings_path

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("#sync-jobs").text).to include("作品与标签同步")
    expect(page.at_css("#sync-jobs tbody").css("tr").size).to eq(1)
    { "posts" => %w[1 1], "tags" => %w[2 1], "comments" => %w[0 0] }.each do |stream, expected|
      row = page.at_css("input[name='sync_controls[#{stream}]']").ancestors("tr").first
      expect(row.css("td")[4, 2].map { |cell| cell.text.strip }).to eq(expected)
    end
  end

  it "loads controls while statistics are unavailable" do
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(true)
    expect(UpstreamMirrorDashboardSnapshotJob).to receive(:perform_async)
    expect(UpstreamMirrorPost).not_to receive(:public_catalog)
    get staff_upstream_mirror_settings_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("待统计", "后台正在准备统计数据")
  end

  it "saves different timings for independent streams" do
    patch sync_controls_staff_upstream_mirror_settings_path, params: {
      sync_controls: { comments: 25, comments_interval: 7, comments_rescan: 4, wiki_pages: 0 }
    }

    expect(response).to redirect_to(staff_upstream_mirror_settings_path)
    settings = UpstreamMirrorSetting.current
    expect(settings.sync_limit("comments")).to eq(25)
    expect(settings.sync_interval("comments")).to eq(7)
    expect(settings.sync_rescan_days("comments")).to eq(4)
    expect(settings.sync_limit("wiki_pages")).to eq(0)
    expect(settings.sync_limit("forum_posts")).to be_positive
  end

  it "accepts old and new disk rows, removes priority, and renders automatic placement" do
    patch cache_storage_staff_upstream_mirror_settings_path, params: { cache_mounts: "50 | 8 | 写入 | /cache-a\n6 | 只读 | /cache-b" }
    expect(UpstreamMirrorSetting.current.cache_mounts.first).to eq("path" => "/cache-a", "reserve_gib" => 8, "enabled" => true)
    get staff_upstream_mirror_settings_path
    expect(response.body).to include("对象存储", "数据库维护", "原件写入占比")
    expect(response.body).not_to include("优先级")
  end
end
