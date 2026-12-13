# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirror::CommunityCatalog do
  include_context "as member"

  it "publishes the comment under a local shadow profile without changing the local comment counter" do
    post = create(:post)
    UpstreamMirrorPost.create!(upstream_id: 555, native_post: post, md5: post.md5)
    record = { "id" => 444, "post_id" => 555, "creator_id" => 333, "creator_name" => "Remote_User",
               "body" => "Mirror test", "created_at" => "2024-01-02T03:04:05Z" }
    UpstreamCommunityEntry.ingest("comments", [record])

    described_class.project("comments")
    described_class.project("comments")

    author = User.find_by!(upstream_id: 333)
    expect(Comment.where(post_id: post.id).pluck(:upstream_id, :creator_id, :body)).to eq([[444, author.id, "Mirror test"]])
    expect(author.pretty_name).to eq("Remote_User")
    expect(User.authenticate(author.name, "anything")).to be_nil
    expect(post.reload.comment_count).to eq(0)
  end
end
