# frozen_string_literal: true
require "rails_helper"

RSpec.describe "Catalog-wide translation synchronization" do
  include_context "as member"
  before do
    allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index)
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
  end

  def mirror(id)
    post = create(:post, image_width: 1000, image_height: 1000)
    UpstreamMirrorPost.create!(upstream_id: id, md5: post.md5, native_post: post,
      upstream_state: "available", upstream_data: { "created_at" => "2025-01-01T00:00:00Z" })
  end

  def payload(id, parent, **changes)
    { "id" => id, "post_id" => parent, "creator_id" => 41, "body" => "translation #{id}",
      "x" => 10, "y" => 20, "width" => 100, "height" => 50, "is_active" => true,
      "created_at" => "2025-02-01T00:00:00Z", "updated_at" => "2025-02-01T00:00:00Z" }.merge(changes.stringify_keys)
  end

  it "projects unrelated works in bounded sweeps, then repairs historical markers without opening any work" do
    rows = [mirror(73_101), mirror(84_202), mirror(95_303)]
    UpstreamCommunityEntry.ingest("notes", rows.each_with_index.map { |row, i| payload(700 + i, row.upstream_id) })
    state = {}
    3.times { UpstreamMirror::PostNotes.project_pending!(state, limit: 1) }
    expect(Note.where(post_id: rows.map(&:native_post_id)).count).to eq(3)
    Post.where(id: rows.map(&:native_post_id)).update_all(last_noted_at: nil)
    4.times { UpstreamMirror::PostNotes.maintain!(state, limit: 1) }
    expect(Post.where(id: rows.map(&:native_post_id)).all?(&:has_notes?)).to be true
  end

  it "does not let one invalid note block later valid notes, and never attaches a mismatched file" do
    bad = mirror(73_102)
    good = mirror(84_203)
    bad.native_post.update_column(:md5, "a" * 32)
    UpstreamCommunityEntry.ingest("notes", [payload(100, bad.upstream_id), payload(200, good.upstream_id)])
    state = {}
    2.times { UpstreamMirror::PostNotes.project_pending!(state, limit: 1) }
    expect(Note.where(post_id: bad.native_post_id)).to be_empty
    expect(Note.find_by!(upstream_id: 200).post_id).to eq(good.native_post_id)
    expect(UpstreamCommunityEntry.find_by!(kind: "notes", upstream_id: 100).projected).to be false
  end

  it "picks up notes fetched before the associated work existed" do
    UpstreamCommunityEntry.ingest("notes", [payload(300, 95_304)])
    state = {}
    UpstreamMirror::PostNotes.project_pending!(state, limit: 10)
    row = mirror(95_304)
    UpstreamMirror::PostNotes.project_pending!(state, limit: 10)
    expect(Note.find_by!(upstream_id: 300).post_id).to eq(row.native_post_id)
  end

  it "refreshes old note edits and deactivation by updated time, independently of note number" do
    row = mirror(95_305)
    data = payload(301, row.upstream_id)
    UpstreamCommunityEntry.ingest("notes", [data])
    UpstreamMirror::PostNotes.project_pending!({}, limit: 10)
    setting = UpstreamMirrorSetting.current
    setting.update_sync_progress!("notes", "backfill_complete" => true)
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    allow(UpstreamMirror::PostNotes).to receive(:request).and_return(false)
    allow(client).to receive(:note_changes).and_return([
      data.merge("body" => "corrected", "is_active" => false, "updated_at" => "2025-03-01T00:00:00Z")])
    allow(client).to receive(:community).with("notes", limit: 100).and_return([])
    UpstreamMirrorCommunityJob.new.perform("notes")
    expect(Note.find_by!(upstream_id: 301)).to have_attributes(body: "corrected", is_active: false)
    expect(row.native_post.reload.has_notes?).to be false
  end

  it "paginates a frozen change window across old IDs and only advances its watermark after all pages" do
    row = mirror(95_306)
    setting = UpstreamMirrorSetting.current
    setting.update!(sync_controls: setting.sync_controls.merge("notes" => 1))
    setting.update_sync_progress!("notes", "backfill_complete" => true, "updates_since" => "2025-01-01T00:00:00Z")
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    allow(UpstreamMirror::PostNotes).to receive(:request).and_return(false)
    allow(client).to receive(:community).with("notes", limit: 1).and_return([])
    allow(client).to receive(:note_changes).and_return([payload(901, row.upstream_id)], [payload(801, row.upstream_id)], [])
    job = UpstreamMirrorCommunityJob.new
    job.perform("notes", true)
    first = setting.reload.sync_progress.fetch("notes")
    expect(first.fetch("updates_cursor")).to eq(901)
    job.perform("notes", true)
    second = setting.reload.sync_progress.fetch("notes")
    expect(second.fetch("updates_through")).to eq(first.fetch("updates_through"))
    expect(second.fetch("updates_since")).to eq("2025-01-01T00:00:00Z")
    job.perform("notes", true)
    expect(setting.reload.sync_progress.fetch("notes")).not_to have_key("updates_cursor")
    expect(Note.where(post_id: row.native_post_id).pluck(:upstream_id)).to contain_exactly(901, 801)
    expect(client).to have_received(:note_changes).with(since: "2025-01-01T00:00:00Z",
      through: first.fetch("updates_through"), page: "b901", limit: 1)
  end


  it "preserves archived translation geometry and creates a separate note for replacement media" do
    old = mirror(95_307)
    initial = payload(910, old.upstream_id)
    UpstreamCommunityEntry.ingest("notes", [initial])
    UpstreamMirror::PostNotes.project_pending!({}, limit: 10)
    old.update_column(:archive_key, "archive")
    replacement = create(:post, image_width: 2000, image_height: 2000)
    current = UpstreamMirrorPost.create!(upstream_id: old.upstream_id, native_post: replacement,
      md5: replacement.md5, upstream_state: "available", upstream_data: old.upstream_data)
    changed = initial.merge("x" => 20, "width" => 200, "body" => "new media translation",
      "updated_at" => "2025-04-01T00:00:00Z")
    UpstreamCommunityEntry.ingest("notes", [changed])
    UpstreamMirror::PostNotes.project_pending!({}, limit: 10)
    expect(Note.find_by!(upstream_id: 910, post_id: old.native_post_id)).to have_attributes(x: 10, width: 100, body: "translation 910")
    expect(Note.find_by!(upstream_id: 910, post_id: current.native_post_id)).to have_attributes(x: 20, width: 200, body: "new media translation")
  end

  it "accepts upstream zero-sized notes and a bounded legacy timestamp skew, but refuses a note from an older work" do
    row = mirror(95_308)
    data = payload(911, row.upstream_id, x: 0, y: 0, width: 0, height: 0, created_at: "2024-12-31T23:59:00Z")
    expect(UpstreamMirror::PostNotes.valid_note?(data, row)).to be true
    expect(UpstreamMirror::PostNotes.valid_note?(data.merge("created_at" => "2024-12-30T00:00:00Z"), row)).to be false
  end

end
