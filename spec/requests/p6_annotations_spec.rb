# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Work translation and reference notes" do
  include_context "as member"

  before do
    allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index)
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    sign_in_as CurrentUser.user
  end

  it "serves locally persisted notes with rendered references, geometry and a repaired ordinary-page marker" do
    post = create(:post, rating: "s", image_width: 1000, image_height: 1000)
    UpstreamMirrorPost.create!(upstream_id: 5_946_175, native_post: post, md5: post.md5, upstream_state: "available")
    note = Note.create!(post: post, creator: CurrentUser.user, creator_ip_addr: "127.0.0.1",
      x: 100, y: 100, width: 200, height: 200, body: "post #5944845")
    note.update_column(:upstream_id, 464_405)
    post.update_column(:last_noted_at, nil)
    get p6_annotations_path(post.id), as: :json
    expect(response).to have_http_status(:ok)
    payload = response.parsed_body
    expect(payload).to include("post_id" => post.id, "md5" => post.md5, "width" => 1000, "height" => 1000, "pending" => false)
    expect(payload.fetch("notes").sole).to include("upstream_id" => 464_405, "x" => 100, "width" => 200)
    expect(payload.fetch("notes").sole.fetch("html")).to include('href="/posts/5944845"')
    expect(post.reload.has_notes?).to be true
    get post_path(post.catalog_key)
    expect(response.body).to include('class="staged-note"', 'data-body="post #5944845"')
  end

  it "rejects notes for an inaccessible work" do
    post = create(:post, rating: "s", is_deleted: true)
    get p6_annotations_path(post.id), as: :json
    expect(response).to have_http_status(:not_found)
  end
end
