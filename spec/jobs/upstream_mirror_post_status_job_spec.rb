# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorPostStatusJob do
  include_context "as member"

  let(:client) { instance_double(UpstreamMirror::Client) }
  let(:created_at) { "2024-01-01T00:00:00Z" }

  before do
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    allow(UpstreamMirror::Client).to receive(:pause_remaining).with(:api).and_return(0)
  end

  def mirror(state: "unavailable", checked_at: 2.days.ago, archive_key: "")
    post = create(:post)
    UpstreamMirrorPost.create!(upstream_id: 681_234, native_post: post, md5: post.md5,
      upstream_state: state, checked_at: checked_at, archive_key: archive_key,
      upstream_data: { "created_at" => created_at })
  end

  def payload(row, **attributes)
    { "id" => row.upstream_id, "created_at" => created_at, "file" => { "md5" => row.md5 } }
      .merge(attributes.stringify_keys)
  end

  it "restores the same identity and switches the cover status" do
    row = mirror
    expect(ApplicationController.helpers.mirror_badges(row)).to include("上游暂未找到")
    allow(client).to receive(:post).with(row.upstream_id).and_return(payload(row))

    described_class.new.perform

    expect(row.reload).to have_attributes(upstream_state: "available", upstream_display_status: :available)
    expect(row.media_check_at).to be_within(5.seconds).of(Time.current)
    expect(ApplicationController.helpers.mirror_badges(row)).to include("e621 有索引", 'data-active="true"')
  end

  it "shows a confirmed deletion and keeps the local work" do
    row = mirror
    allow(client).to receive(:post).with(row.upstream_id).and_return(payload(row, flags: { "deleted" => true }))

    expect { described_class.new.perform }.not_to change(Post, :count)
    expect(row.reload.upstream_display_status).to eq(:deleted)
    expect(ApplicationController.helpers.mirror_badges(row)).to include("上游已删除")
  end

  it "leaves archived identities and recent checks alone, even if their number was reused" do
    archived = mirror(archive_key: "archive")
    fresh = mirror(checked_at: 5.minutes.ago)
    expect(client).not_to receive(:post)

    described_class.new.perform

    expect(archived.reload.upstream_state).to eq("unavailable")
    expect(fresh.reload.upstream_state).to eq("unavailable")
  end

  it "does not apply a response with the same checksum and a conflicting publication time" do
    row = mirror
    allow(client).to receive(:post).with(row.upstream_id).and_return(payload(row, created_at: "2025-01-01T00:00:00Z"))

    described_class.new.perform

    expect(row.reload).to have_attributes(upstream_state: "unavailable")
    expect(row.upstream_data.fetch("created_at")).to eq(created_at)
  end

  it "keeps previous status and check time on a transient API failure" do
    row = mirror
    checked_at = row.reload.checked_at
    allow(client).to receive(:post).with(row.upstream_id).and_raise(UpstreamMirror::Client::Unavailable, "API timeout")

    described_class.new.perform

    expect(row.reload).to have_attributes(upstream_state: "unavailable", checked_at: checked_at)
    expect(UpstreamMirrorSetting.current.sync_progress.dig("post_status_recheck", "error")).to eq("API timeout")
  end

  it "records the time of a continued 404 without rewriting an explicit deletion" do
    row = mirror(state: "deleted")
    allow(client).to receive(:post).with(row.upstream_id).and_raise(UpstreamMirror::Client::Missing)

    described_class.new.perform

    expect(row.reload.upstream_display_status).to eq(:deleted)
    expect(row.checked_at).to be_within(5.seconds).of(Time.current)
  end
end
