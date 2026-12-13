# frozen_string_literal: true
require "rails_helper"

RSpec.describe "periodic synchronization of old content" do
  include_context "as member"
  before do
    allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index)
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
  end

  it "has a recurring rescan policy for every registered stream" do
    setting = UpstreamMirrorSetting.current
    UpstreamMirrorSetting::SYNC_STREAMS.each_key { |kind| expect(setting.sync_rescan_days(kind)).to be_positive }
  end

  it "checks edits to old comments with a frozen window and does not advance an incomplete cursor" do
    client = instance_double(UpstreamMirror::Client)
    state = {}
    payload = { "id" => 21, "post_id" => 5, "creator_id" => 8, "body" => "changed" }
    expect(client).to receive(:community_changes).with("comments", since: anything, through: anything, page: nil, limit: 1).and_return([payload])
    job = UpstreamMirrorCommunityJob.new
    job.send(:sync_record_changes, client, "comments", 1, state)
    boundary = state["updates_through"]
    expect(state["updates_cursor"]).to eq(21)
    expect(client).to receive(:community_changes).with("comments", since: anything, through: boundary, page: "b21", limit: 1).and_return([])
    job.send(:sync_record_changes, client, "comments", 1, state)
    expect(state).not_to have_key("updates_cursor")
    expect(Time.iso8601(state["updates_since"])).to eq(Time.iso8601(boundary) - 1.minute)
  end

  it "synchronizes translations and references for multiple unrelated newly imported works in one validated batch" do
    rows = [461_001, 461_002].map do |id|
      post = create(:post, image_width: 1000, image_height: 1000)
      UpstreamMirrorPost.create!(upstream_id: id, native_post: post, md5: post.md5,
        upstream_state: "available", upstream_data: { "created_at" => "2025-01-01T00:00:00Z" })
    end
    payloads = rows.each_with_index.map do |row, i|
      { "id" => 991_001 + i, "post_id" => row.upstream_id, "creator_id" => 41, "body" => i.zero? ? "translation" : "post ##{rows.first.upstream_id}",
        "x" => 1, "y" => 2, "width" => 50, "height" => 40, "is_active" => true,
        "created_at" => "2025-02-01T00:00:00Z", "updated_at" => "2025-02-01T00:00:00Z" }
    end
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    expect(client).to receive(:posts).with(tags: "status:any id:461001,461002", limit: 2).and_return(
      rows.map { |row| { "id" => row.upstream_id, "file" => { "md5" => row.md5 }, "created_at" => row.upstream_data["created_at"] } })
    expect(client).to receive(:notes_for_posts).with(rows.map(&:upstream_id), page: nil, limit: 100).and_return(payloads)
    UpstreamMirrorNotesBatchJob.new.perform(rows.map { |row| [row.id, row.md5, row.native_post_id, row.upstream_data["created_at"]] })
    expect(Note.where(post_id: rows.map(&:native_post_id)).count).to eq(2)
    expect(rows.map { |row| row.native_post.reload.has_notes? }).to eq([true, true])
  end
end
