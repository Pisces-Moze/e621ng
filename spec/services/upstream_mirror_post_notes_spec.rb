# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirror::PostNotes do
  include_context "as member"

  before { allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index) }

  let(:post) { create(:post, rating: "s", image_width: 826, image_height: 1169) }
  let(:row) do
    UpstreamMirrorPost.create!(upstream_id: 6_318_935, native_post: post, md5: post.md5, upstream_state: "available",
      upstream_data: { "created_at" => "2026-04-08T11:29:47Z", "width" => 826, "height" => 1169 })
  end
  let(:note) do
    { "id" => 488_367, "post_id" => row.upstream_id, "creator_id" => 2_311_935,
      "created_at" => "2026-04-13T09:09:53Z", "updated_at" => "2026-04-13T09:09:53Z", "version" => 2,
      "x" => 549, "y" => 610, "width" => 198, "height" => 57, "body" => "Translation", "is_active" => true }
  end
  let(:client) { instance_double(UpstreamMirror::Client) }

  before do
    allow(client).to receive(:post).with(row.upstream_id).and_return(
      "id" => row.upstream_id, "file" => { "md5" => row.md5 }, "created_at" => row.upstream_data["created_at"])
    allow(client).to receive(:notes).and_return([note])
  end

  it "imports translation geometry and restores the marker used by the ordinary post page" do
    expect(described_class.sync!(row, client: client)).to be true
    imported = Note.find_by!(upstream_id: note.fetch("id"))
    expect(imported.attributes).to include("post_id" => post.id, "x" => 549, "y" => 610, "body" => "Translation")
    expect(post.reload.has_notes?).to be true
    expect(row.reload.upstream_data.dig("annotations", "md5")).to eq(post.md5)
  end

  it "also refreshes the marker during global note projection and deactivates upstream notes without deleting local notes" do
    UpstreamCommunityEntry.ingest("notes", [note])
    UpstreamMirror::ReferenceCatalog.project("notes", upstream_ids: [note["id"]], limit: 5)
    expect(post.reload.has_notes?).to be true
    inactive = note.merge("x" => 0, "y" => 0, "width" => 0, "height" => 0, "is_active" => false, "updated_at" => "2026-04-14T09:09:53Z", "version" => 3)
    UpstreamCommunityEntry.ingest("notes", [inactive])
    UpstreamMirror::ReferenceCatalog.project("notes", upstream_ids: [note["id"]], limit: 5)
    expect(Note.find_by!(upstream_id: note["id"]).is_active).to be false
    expect(post.reload.has_notes?).to be false
  end

  it "repairs previously imported notes while upstream access is disabled" do
    described_class.sync!(row, client: client)
    post.update_column(:last_noted_at, nil)
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    expect(described_class.request(post.reload)).to be false
    expect(post.has_notes?).to be true
  end

  it "refuses the same upstream number with a different file or creation time" do
    allow(client).to receive(:post).and_return("id" => row.upstream_id, "file" => { "md5" => "f" * 32 },
      "created_at" => row.upstream_data["created_at"])
    expect { described_class.sync!(row, client: client) }.to raise_error(UpstreamMirror::Client::Unavailable, /文件指纹/)
    expect(Note.where(post_id: post.id)).to be_empty
    allow(client).to receive(:post).and_return("id" => row.upstream_id, "file" => { "md5" => row.md5 },
      "created_at" => "2026-05-01T00:00:00Z")
    expect { described_class.sync!(row, client: client) }.to raise_error(UpstreamMirror::Client::Unavailable)
  end

  it "does not attach another work's notes or accept out-of-bounds coordinates" do
    allow(client).to receive(:notes).and_return([note.merge("post_id" => row.upstream_id + 1)])
    expect { described_class.sync!(row, client: client) }.to raise_error(UpstreamMirror::Client::Unavailable, /坐标/)
    allow(client).to receive(:notes).and_return([note.merge("x" => 825)])
    expect { described_class.sync!(row, client: client) }.to raise_error(UpstreamMirror::Client::Unavailable)
  end

  it "persists retry reasons without deleting cached notes and lets Sidekiq retain the retry" do
    described_class.sync!(row, client: client)
    allow(described_class).to receive(:sync!).and_raise(UpstreamMirror::Client::Paused, "Upstream busy")
    expect {
      UpstreamMirrorNotesJob.new.perform(row.id, row.md5, post.id, row.upstream_data["created_at"])
    }.to raise_error(UpstreamMirror::Client::Paused)
    state = row.reload.upstream_data.fetch("annotations")
    expect(state).to include("attempts" => 1, "error" => "Upstream busy", "md5" => post.md5)
    expect(Time.iso8601(state.fetch("retry_at"))).to be > Time.current
    expect(post.notes.active.count).to eq(1)
  end

  it "abandons the import when the local media identity changes during the request" do
    allow(client).to receive(:notes) do
      row.update_column(:md5, "e" * 32)
      [note]
    end
    # Capture the original identity before the simulated replacement.
    expect(described_class.sync!(row, client: client)).to be false
    expect(Note.where(post_id: post.id)).to be_empty
  end
end
