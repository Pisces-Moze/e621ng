# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamCommunityEntry do
  it "updates a relationship's review state by upstream ID and tag pair while rejecting stale and mismatched records" do
    record = { "id" => 900, "antecedent_name" => "old_tag", "consequent_name" => "main_tag",
               "status" => "pending", "created_at" => "2025-01-01T00:00:00Z", "updated_at" => "2025-01-01T00:00:00Z" }
    described_class.ingest("tag_implications", [record])
    approved = record.merge("status" => "active", "updated_at" => "2025-02-01T00:00:00Z")
    described_class.ingest("tag_implications", [approved])
    described_class.ingest("tag_implications", [record])
    described_class.ingest("tag_implications", [approved.merge("consequent_name" => "another_tag", "status" => "deleted")])
    expect(described_class.find_by!(kind: "tag_implications", upstream_id: 900).payload).to eq(approved)
  end
end
