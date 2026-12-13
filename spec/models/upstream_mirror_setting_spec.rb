# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorSetting do
  it "applies separate polling intervals and historical rescan periods to each stream" do
    settings = described_class.new(
      sync_controls: { "comments" => 25, "comments_interval" => 10, "comments_rescan" => 3, "wiki_pages" => 0 },
      sync_progress: { "comments" => { "last_attempt" => 5.minutes.ago.iso8601 } }
    )

    expect(settings.sync_limit("comments")).to eq(25)
    expect(settings.sync_due?("comments")).to be false
    expect(settings.sync_due?("comments", force: true)).to be true
    expect(settings.sync_due?("wiki_pages", force: true)).to be false
    expect(settings.sync_due?("forum_topics")).to be true
    expect(settings.sync_rescan_due?("comments", 2.days.ago.iso8601)).to be false
    expect(settings.sync_rescan_due?("comments", 4.days.ago.iso8601)).to be true
  end

  it "waits until the mirror is idle and honors a window that crosses midnight" do
    settings = described_class.new(idle_after_minutes: 10, idle_batch: 3, idle_window_start: "23:00", idle_window_end: "02:00")
    now = Time.find_zone!("Asia/Shanghai").local(2026, 11, 26, 0, 30)
    redis = double("Redis")
    allow(Sidekiq).to receive(:redis).and_yield(redis)
    allow(UpstreamMirror::Client).to receive(:pause_remaining).with(:media).and_return(0)
    allow(redis).to receive(:call).with("GET", described_class::VISIT_KEY).and_return((now - 9.minutes).to_i.to_s)

    expect(settings.idle_cache_allowed?(now: now)).to be false
    expect(settings.idle_cache_allowed?(now: now + 2.minutes)).to be true
    expect(settings.idle_cache_allowed?(now: now + 3.hours)).to be false
  end
end
