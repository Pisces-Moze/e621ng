# frozen_string_literal: true

require "rails_helper"

RSpec.describe "p6+ feed" do
  include_context "as member"

  before { allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index) }

  it "shows projected comments and snapshot-only upstream comments once, with the work's total" do
    reader = CurrentUser.user
    post = create(:post, rating: "s")
    projected = create(:comment, post: post, body: "Projected upstream", creator_ip_addr: "127.0.0.1")
    projected.update_columns(upstream_id: 7_000_001)
    UpstreamMirrorPost.create!(upstream_id: 8_000_001, native_post: post, md5: post.md5, upstream_state: "available",
      upstream_data: { "comment_count" => 12 }, upstream_comments: [
        { "id" => projected.upstream_id, "body" => "Duplicate snapshot" },
        { "id" => 7_000_002, "body" => "Snapshot only", "creator_name" => "Remote", "creator_id" => 7_000_003 },
      ])
    sign_in_as reader
    get p6_comments_path(post.id), as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch("count")).to eq(post.reload.display_comment_count)
    expect(response.parsed_body.fetch("comments").pluck("body")).to match_array(["Projected upstream", "Snapshot only"])
  end

  it "hydrates a mirrored work's staged comments on first open" do
    reader = CurrentUser.user
    post = create(:post, rating: "s")
    mirror = UpstreamMirrorPost.create!(upstream_id: 8_000_019, native_post: post, md5: post.md5, upstream_state: "available",
      upstream_data: { "comment_count" => 19 })
    UpstreamCommunityEntry.ingest("comments", [{ "id" => 7_000_019, "post_id" => mirror.upstream_id,
      "creator_id" => 7_000_018, "creator_name" => "Upstream", "body" => "Waiting to be projected" }])
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    sign_in_as reader
    get p6_comments_path(post.id), as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("count" => 19)
    expect(response.parsed_body.fetch("comments").pluck("body")).to eq(["Waiting to be projected"])
  end

  it "returns one personalized work immediately and continues without repeating it" do
    reader = CurrentUser.user
    first, second = create_list(:post, 2, rating: "s")
    sign_in_as reader
    allow_any_instance_of(P6Controller).to receive(:quick_recommendation_ids).with(reader).and_return([first.id])
    expect_any_instance_of(P6Controller).to receive(:recommendation_ids).with(reader).once.and_return([first.id, second.id])
    get p6_feed_path(view: "douyin", early: "1"), as: :json
    expect(response.parsed_body.fetch("items").pluck("aweme_id")).to eq([first.id.to_s])
    get response.parsed_body.fetch("next"), as: :json
    expect(response.parsed_body.fetch("items").pluck("aweme_id")).to eq([second.id.to_s])
  end

  it "returns just the first hot work before loading the next batch" do
    sign_in_as CurrentUser.user
    posts = create_list(:post, 3, rating: "s")
    posts.each_with_index { |post, index| post.update_columns(hotness: 10 - index) }
    get p6_feed_path(view: "douyin", early: "1", channel: "hot"), as: :json
    expect(response.parsed_body.fetch("items").pluck("aweme_id")).to eq([posts.first.id.to_s])
    get response.parsed_body.fetch("next"), as: :json
    expect(response.parsed_body.fetch("items").pluck("aweme_id")).to eq(posts.drop(1).map { |post| post.id.to_s })
  end

  it "uses the existing recommendation engine and records an authorized media view" do
    reader = CurrentUser.user
    post = create(:post, rating: "s", uploader: create(:user))
    create(:post, rating: "s", parent: post, image_width: 111, image_height: 222)
    create(:post, rating: "s", parent: post, image_width: 333, image_height: 444)
    sign_in_as reader
    allow_any_instance_of(P6Controller).to receive(:recommendation_ids).with(reader).and_return([post.id])
    get p6_path
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('script[src^="/p6-douyin/feed.js?v="]')).to be_present
    routes = JSON.parse(page.at_css("#app")["data-routes"])
    expect(routes).to include("upload" => new_upload_path, "messages" => dmails_path, "profile" => user_path(reader))
    get p6_feed_path(view: "douyin"), as: :json
    card = response.parsed_body.fetch("items").sole
    expect(card).to include("aweme_id" => post.id.to_s, "image" => true)
    expect(card.fetch("image_count")).to eq(3)
    images = card.fetch("images")
    expect(images.length).to eq(3)
    expect(images.first).to include("md5" => post.md5, "annotations_url" => p6_annotations_path(post.id))
    expect(images.map { |image| image.dig("quality", "original") }.uniq.length).to eq(3)
    expect(images.map { |image| [image.fetch("width"), image.fetch("height")] }).to eq([[640, 480], [111, 222], [333, 444]])
    expect(images.map { |image| image.fetch("url_list").first }).to all(start_with("/"))
    expect(card.fetch("author")).to include("uid" => "artist-#{post.subscribable_artist_tags.first.id}")
    get card.dig("author", "panel"), as: :json
    expect(response.parsed_body).to include("name" => post.subscribable_artist_tags.first.name.tr("_", " "), "own" => false)
    expect(response.parsed_body.fetch("works").find { |work| work["id"] == post.id }).to include(
      "digg_count" => post.display_up_score, "comment_count" => post.visible_comment_count(reader))
    get p6_profile_path(post.uploader.id, tab: "saved")
    expect(response).to have_http_status(:not_found)
    post card.dig("urls", "vote"), params: { score: 1 }, as: :json
    expect(PostVote.find_by(user: reader, post: post)&.score).to eq(1)
    post card.dig("urls", "favorite"), params: { post_id: post.id }, as: :json
    expect(Favorite.exists?(user_id: reader.id, post_id: post.id)).to be true
    get p6_profile_path(reader.id, tab: "saved"), as: :json
    expect(response.parsed_body.fetch("works").pluck("id")).to include(post.id)
    post card.dig("urls", "visit"), params: { recommended: card["proof"] }, as: :json
    expect(RecommendationVisit.find_by!(user_id: reader.id, post_id: post.id).recommended_at).to be_present
    put p6_follow_path(post.id), params: { enabled: true }, as: :json
    expect(response.parsed_body).to include("following" => true)
    get p6_comments_path(post.id), as: :json
    expect(response.parsed_body).to include("comments")
    post comments_path(format: :json), params: { comment: { post_id: post.id, body: "从 p6+ 发布" } }, as: :json
    expect(Comment.exists?(post_id: post.id, creator_id: reader.id, body: "从 p6+ 发布")).to be true
    %w[hot latest].each do |channel|
      order = channel == "hot" ? "order:hot" : "order:created"
      allow(Post).to receive(:tag_match).with(order).and_return(Post.where(id: post.id))
      get p6_feed_path(channel: channel)
      expect(response).to have_http_status(:ok)
    end
  end
end
