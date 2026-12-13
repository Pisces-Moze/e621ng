# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorCommunityJob do
  it "activates an older mirror alias when upstream approves it and keeps local requests in the review queue" do
    local_alias = CurrentUser.scoped(create(:admin_user)) { create(:tag_alias) }
    record = { "id" => 900, "antecedent_name" => "old_tag", "consequent_name" => "main_tag",
               "status" => "pending", "creator_id" => 41, "created_at" => "2025-01-01T00:00:00Z",
               "updated_at" => "2025-01-01T00:00:00Z" }
    UpstreamCommunityEntry.ingest("tag_aliases", [record])
    UpstreamMirror::ReferenceCatalog.project("tag_aliases", limit: 100)
    expect(AdminDashboard.new.tag_aliases).to eq([local_alias])

    settings = UpstreamMirrorSetting.current
    settings.update_sync_progress!("tag_aliases", "backfill_complete" => true)
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    allow(client).to receive(:community_changes).and_return([])
    allow(client).to receive(:community).with("tag_aliases", limit: 100, order: "updated_at").and_return([])
    allow(client).to receive(:community).with("tag_aliases", limit: 100).and_return([])
    expect(client).to receive(:tag_aliases_by_id).with([900]).and_return([
      record.merge("status" => "active", "approver_id" => 52, "updated_at" => "2025-02-01T00:00:00Z")
    ])

    described_class.new.perform("tag_aliases")

    mirrored_alias = TagAlias.find_by!(upstream_id: 900)
    expect(mirrored_alias.status).to eq("active")
    expect(mirrored_alias.approver.upstream_id).to eq(52)
    expect(TagAlias.to_aliased(["old_tag"])).to eq(["main_tag"])
    expect(local_alias.reload.status).to eq("pending")
    expect(AdminDashboard.new.tag_aliases).to eq([local_alias])
  end

  it "rechecks upstream implications by identity and keeps them out of the local queue" do
    record = { "id" => 901, "antecedent_name" => "old_implication", "consequent_name" => "main_tag",
               "status" => "pending", "creator_id" => 41, "created_at" => "2025-01-01T00:00:00Z",
               "updated_at" => "2025-01-01T00:00:00Z" }
    UpstreamCommunityEntry.ingest("tag_implications", [record])
    UpstreamMirror::ReferenceCatalog.project("tag_implications", limit: 100)
    mirrored = TagImplication.find_by!(upstream_id: 901)
    expect(AdminDashboard.new.tag_implications).to be_empty
    expect(mirrored.approvable_by?(create(:admin_user))).to be(false)

    UpstreamMirrorSetting.current.update_sync_progress!("tag_implications", "backfill_complete" => true)
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, new: client)
    allow(client).to receive(:community_changes).and_return([])
    allow(client).to receive(:community).with("tag_implications", limit: 100, order: "updated_at").and_return([])
    allow(client).to receive(:community).with("tag_implications", limit: 100).and_return([])
    expect(client).to receive(:tag_implications_by_id).with([901]).and_return([
      record.merge("status" => "active", "approver_id" => 52, "updated_at" => "2025-02-01T00:00:00Z")
    ])

    described_class.new.perform("tag_implications")
    expect(mirrored.reload.status).to eq("active")
    expect(mirrored.approver.upstream_id).to eq(52)
  end
end
