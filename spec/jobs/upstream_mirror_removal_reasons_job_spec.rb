# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorRemovalReasonsJob do
  it "retains cached media and imports only deletion reasons verified against the same work" do
    created_at = "2026-11-27T09:00:00Z"
    removed_at = "2026-11-27T10:00:00Z"
    checksum = "a" * 32
    mirror = UpstreamMirrorPost.create!(upstream_id: 123, md5: checksum, cached_at: Time.current,
                                       upstream_state: "deleted", upstream_data: { "created_at" => created_at })
    other = UpstreamMirrorPost.create!(upstream_id: 124, md5: "b" * 32, cached_at: Time.current,
                                       upstream_state: "deleted", upstream_data: { "created_at" => created_at })
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    snapshot = { "created_at" => created_at, "updated_at" => removed_at, "files" => { "meta" => { "md5" => checksum } },
                 "flags" => { "deleted" => true } }
    allow(client).to receive(:post).with(123).and_return(snapshot)
    allow(client).to receive(:post).with(124).and_return(snapshot)
    deletion = { "post_id" => 123, "is_deletion" => true, "reason" => "Public reason", "creator_id" => 8, "created_at" => removed_at }
    expect(client).to receive(:post_flags).with(123).and_return([
      deletion, deletion.merge("post_id" => 124), deletion.merge("is_deletion" => false),
      deletion.merge("created_at" => "2026-11-27T11:00:00Z")
    ])

    described_class.new.perform

    expect(mirror.reload.cached_at).to be_present
    expect(mirror.upstream_data.dig("removal_review", "reasons")).to eq([deletion.slice("reason", "creator_id", "created_at")])
    expect(other.reload.upstream_data.dig("removal_review", "reasons")).to be_nil
  end
end
