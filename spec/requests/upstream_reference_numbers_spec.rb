# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Upstream tag and wiki numbers" do
  it "uses upstream numbers while preserving a separate URL for colliding local identifiers" do
    admin = create(:admin_user)
    sign_in_as admin
    local_tag = Tag.create!(name: "local_number_sample", category: 0)
    UpstreamMirrorTag.ingest([{ "id" => local_tag.id, "name" => "mirrored_number_sample", "category" => 5, "post_count" => 10 }])
    UpstreamMirror::NativeCatalog.sync_tags
    mirror = Tag.find_by!(name: "mirrored_number_sample")
    expect(mirror.upstream_id).to eq(local_tag.id)
    mirror.update_column(:upstream_id, nil)
    expect(UpstreamMirror::NativeCatalog.backfill_tag_numbers).to eq(1)
    mirror.reload
    get tag_path(mirror, format: :json)
    expect(response.parsed_body).to include("id" => local_tag.id, "name" => mirror.name)
    get tag_path(local_tag, format: :json)
    expect(response.parsed_body).to include("public_id" => local_tag.to_param, "name" => local_tag.name)

    local_wiki = CurrentUser.scoped(admin) { create(:wiki_page, title: "local_number_sample") }
    UpstreamCommunityEntry.ingest("wiki_pages", [{ "id" => local_wiki.id, "title" => "mirrored_number_sample",
      "body" => "Mirrored description", "creator_id" => 174, "created_at" => "2025-01-01T00:00:00Z" }])
    UpstreamMirror::ReferenceCatalog.project("wiki_pages", limit: 10)
    wiki = WikiPage.find_by!(upstream_id: local_wiki.id)
    get wiki_page_path(wiki, format: :json)
    expect(response.parsed_body).to include("id" => local_wiki.id, "title" => wiki.title)
    get wiki_page_path(local_wiki, format: :json)
    expect(response.parsed_body).to include("public_id" => local_wiki.to_param, "title" => local_wiki.title)
  end
end
