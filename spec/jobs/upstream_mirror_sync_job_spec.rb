# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorSyncJob do
  it "updates tags and descriptions on older works from the change feed without removing their media cache" do
    settings = UpstreamMirrorSetting.current
    settings.update!(post_change_cursor: 9_999, post_backfill_complete: true, idle_batch: 0)
    post = UpstreamMirrorPost.ingest([
      { "id" => 123, "tags" => ["old_tag"], "description" => "old description" }
    ], observed_at: 1.minute.ago).first
    post.update!(cached_at: Time.current)
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    allow(client).to receive(:posts).with(limit: 60).and_return([])
    allow(client).to receive(:tags).with(page: nil).and_return([])
    expect(client).to receive(:posts).with(tags: "status:any change:>9999 order:change_asc", limit: 320).and_return([
      { "id" => 123, "change_seq" => 10_005, "created_at" => "2024-01-01T00:00:00Z", "tags" => ["new_tag"], "description" => "new description" }
    ])

    described_class.new.perform

    expect(post.reload).to have_attributes(description: "new description", tag_names: ["new_tag"], cached_at: be_present)
    expect(settings.reload.post_change_cursor).to eq(10_005)
  end
end
