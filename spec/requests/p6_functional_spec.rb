# frozen_string_literal: true
require "rails_helper"

RSpec.describe "p6+ functional integration" do
  include_context "as member"

  before do
    allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index)
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
  end

  it "maps every author follow to the site's artist subscription and counts distinct subscribers" do
    reader = CurrentUser.user
    work = create(:post, rating: "s", up_score: 12)
    actor = P6Author.for_post(work)
    sign_in_as reader
    put p6_author_follow_path(actor.key), params: { enabled: true }, as: :json
    expect(response).to have_http_status(:ok)
    expect(TagSubscription.where(user_id: reader.id, tag_id: actor.tag.id)).to exist
    expect(SavedSearch.regular.where(user_id: reader.id, name: "p6_author_#{work.uploader_id}")).not_to exist
    get p6_profile_path(actor.key), as: :json
    expect(response.parsed_body.dig("user", "follower_count")).to eq(1)
    expect(response.parsed_body.dig("user", "total_favorited")).to eq(12)
    expect(response.parsed_body.dig("user", "follow_status")).to eq(1)
    put p6_follow_path(work.id), params: { enabled: false }, as: :json
    expect(response.parsed_body).to include("following" => false)
    expect(TagSubscription.where(user_id: reader.id, tag_id: actor.tag.id)).not_to exist
  end

  it "reads existing site follows, positive votes and favorites for the visible work" do
    reader = CurrentUser.user
    work = create(:post, rating: "s")
    other = create(:post, rating: "s")
    actor = P6Author.for_post(work)
    TagSubscription.subscribe!(reader, [actor.tag.name])
    vote = PostVote.create!(user: reader, post: work, score: 1)
    favorite = Favorite.create!(user_id: reader.id, post_id: work.id)
    PostVote.create!(user: reader, post: other, score: -1)
    sign_in_as reader

    get p6_interaction_state_path(work.id), as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("isLoved" => true, "isCollect" => true,
                                           "isAttention" => true, "author_uid" => actor.key)
    get p6_interaction_state_path(other.id), as: :json
    expect(response.parsed_body).to include("isLoved" => false, "isCollect" => false)

    vote.destroy!
    favorite.destroy!
    TagSubscription.where(user_id: reader.id, tag_id: actor.tag.id).destroy_all
    get p6_interaction_state_path(work.id), as: :json
    expect(response.parsed_body).to include("isLoved" => false, "isCollect" => false, "isAttention" => false)
  end

  it "returns real liked, uploaded and saved works with full media while keeping private tabs private" do
    reader = CurrentUser.user
    work = create(:post, rating: "s", uploader: reader)
    liked = create(:post, rating: "s", uploader: create(:user))
    PostVote.create!(user: reader, post: liked, score: 1)
    Favorite.create!(user_id: reader.id, post_id: work.id)
    sign_in_as reader
    { "works" => work, "liked" => liked, "saved" => work }.each do |tab, expected|
      get p6_profile_path(reader.id, tab: tab), as: :json
      expect(response).to have_http_status(:ok)
      result = response.parsed_body.fetch("works").find { |item| item["id"] == expected.id }
      expect(result.dig("item", "aweme_id")).to eq(expected.id.to_s)
      expect(result.dig("item", "quality", "original")).to be_present
      expect(result.fetch("item")).to include("isLoved" => (tab == "liked"), "isCollect" => (expected == work))
    end
    get p6_profile_path(liked.uploader_id, tab: "liked"), as: :json
    expect(response).to have_http_status(:not_found)
  end

  it "keeps local comment votes when upstream edits its score and exposes both directions" do
    reader = CurrentUser.user
    work = create(:post, rating: "s")
    row = UpstreamMirrorPost.create!(upstream_id: 931_001, native_post: work, md5: work.md5, upstream_state: "available")
    payload = { "id" => 941_001, "post_id" => row.upstream_id, "creator_id" => 951_001,
                "body" => "upstream comment", "score" => 19, "created_at" => "2025-01-01T00:00:00Z" }
    UpstreamCommunityEntry.ingest("comments", [payload])
    UpstreamMirror::CommunityCatalog.project("comments", limit: 20)
    comment = Comment.find_by!(upstream_id: payload["id"], post_id: work.id)
    sign_in_as reader
    post comment_votes_path(comment.id, format: :json), params: { score: 1 }, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("score" => 20, "our_score" => 1)
    UpstreamCommunityEntry.ingest("comments", [payload.merge("score" => 30, "updated_at" => "2026-01-01T00:00:00Z")])
    UpstreamMirror::CommunityCatalog.project("comments", limit: 20)
    expect(comment.reload).to have_attributes(score: 31, upstream_score: 30)
    post comment_votes_path(comment.id, format: :json), params: { score: -1 }, as: :json
    expect(response.parsed_body).to include("score" => 29, "our_score" => -1)
    get p6_comments_path(work.id), as: :json
    displayed = response.parsed_body.fetch("comments").find { |entry| entry["id"] == comment.id }
    expect(displayed).to include("score" => 29, "our_score" => -1)
    expect(displayed.fetch("avatar")).to start_with("/users/")
    expect(displayed.fetch("vote")).to eq(comment_votes_path(comment.id, format: :json))
  end

  it "never serves a hidden work's comment through the vote endpoint" do
    reader = CurrentUser.user
    work = create(:post, rating: "s")
    entry = create(:comment, post: work)
    work.update_column(:is_comment_disabled, true)
    sign_in_as reader
    post comment_votes_path(entry.id, format: :json), params: { score: 1 }, as: :json
    expect(response).to have_http_status(:not_found)
    expect(CommentVote.where(comment_id: entry.id, user_id: reader.id)).not_to exist
  end

  it "recommends other artists sharing the current author's topics and excludes subscriptions" do
    reader = CurrentUser.user
    first = create(:post, rating: "s", tag_string: "artist_one common_topic")
    second = create(:post, rating: "s", tag_string: "artist_two common_topic")
    Tag.where(name: %w[artist_one artist_two]).update_all(category: Tag.categories.artist)
    actor = P6Author.for_post(first.reload)
    sign_in_as reader
    get "/p6-feed/profiles/#{actor.key}/recommendations", as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch("authors").pluck("uid")).to include(P6Author.for_post(second.reload).key)
    TagSubscription.subscribe!(reader, ["artist_two"])
    get "/p6-feed/profiles/#{actor.key}/recommendations", as: :json
    expect(response.parsed_body.fetch("authors").pluck("uid")).not_to include(P6Author.for_post(second.reload).key)
  end
end
