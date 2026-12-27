# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Personal recommendations" do
  let(:member) { create(:user) }
  let(:admin) { create(:admin_user) }

  before do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
  end

  def make_post(tags)
    CurrentUser.scoped(admin) { create(:post, tag_string: tags) }
  end

  it "requires login and renders the gallery with same-author and matching-tag works first" do
    get recommendations_path
    expect(response).to redirect_to(new_session_path(url: recommendations_path))
    sign_in_as member
    liked = make_post("artist:sample_artist woodland")
    strongest = make_post("sample_artist woodland")
    author_only = make_post("sample_artist highway")
    tag_only = make_post("artist:other_artist woodland")
    deleted = make_post("sample_artist woodland")
    deleted.update_columns(is_deleted: true)
    Favorite.create!(user: member, post: liked)
    allow(Post).to receive(:tag_match).and_return(Post.where(id: [liked, strongest, author_only, tag_only, deleted].map(&:id)))

    get recommendations_path
    frozen_url = response.location
    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    page = Nokogiri::HTML(response.body)
    order = page.css(".posts-container article.thumbnail").pluck("data-id").map(&:to_i)
    expect(order.first).to eq(strongest.id)
    expect(order).to match_array([strongest.id, author_only.id, tag_only.id])
    expect(page.at_css(".posts-container .thm-link")["href"]).to include("from_recommendation=")
    expect(page.at_css(".posts-container .thm-link")["href"]).to include("rec_list=")

    expect_any_instance_of(RecommendationsController).not_to receive(:recommendation_ids)
    get frozen_url
    expect(Nokogiri::HTML(response.body).css(".posts-container article.thumbnail").pluck("data-id").map(&:to_i)).to eq(order)
  end

  it "filters delivered cards on refresh without marking an entire frozen list as seen" do
    sign_in_as member
    stub_const("RecommendationsController::PAGE_SIZE", 3)
    works = Array.new(10) { make_post("woodland") }
    allow(Post).to receive(:tag_match).and_return(Post.where(id: works.map(&:id)))
    batches = 3.times.map do
      get recommendations_path(refresh: 1)
      follow_redirect!
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body).css(".posts-container article.thumbnail").pluck("data-id").map(&:to_i)
    end
    expect(batches.flatten.uniq.size).to eq(9)
    expect(RecommendationVisit.where(user_id: member.id)).to be_empty
  end

  it "uses the normal gallery controls, sidebar and paginator while preserving filters" do
    sign_in_as member
    stub_const("RecommendationsController::PAGE_SIZE", 1)
    samples = [make_post("woodland"), make_post("woodland")]
    expect(Post).to receive(:tag_match).with("woodland rating:s order:created").and_return(Post.where(id: samples.map(&:id)))
    expect(Post).to receive(:tag_match).with("woodland rating:s order:score").and_return(Post.none)

    get recommendations_path(tags: "woodland rating:s")
    follow_redirect!
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css(".post-index .post-workspace-search form")["action"]).to eq(recommendations_path)
    expect(page.at_css(".post-index aside #tag-box")).to be_present
    expect(page.at_css('nav.pagination.numbered [aria-current="page"]').text).to eq("1")
    next_page = page.at_css("a#paginator-next")["href"]
    expect(Rack::Utils.parse_query(URI.parse(next_page).query)).to include("page" => "2", "tags" => "woodland rating:s")
  end

  it "finds new works for a single preferred tag outside the popular pool" do
    sign_in_as member
    liked = make_post("woodland quiet_path")
    match = make_post("woodland")
    generic = make_post("highway")
    Favorite.create!(user: member, post: liked)
    allow(Post).to receive(:tag_match).and_return(Post.where(id: generic.id))
    expect(Post).to receive(:tag_match).with("woodland order:created", free_tags_count: 2)
                                       .and_return(Post.where(id: match.id))

    get recommendations_path
    follow_redirect!
    order = Nokogiri::HTML(response.body).css(".posts-container article.thumbnail").pluck("data-id").map(&:to_i)
    expect(order).to eq([match.id, generic.id])
  end

  it "records only the signed-in user's visits and links attribution to the correct account and work" do
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    post_record = make_post("woodland")
    other_user = create(:user)
    sign_in_as member
    token = RecommendationVisit.token(other_user, post_record)
    get post_path(post_record, from_recommendation: token)
    expect(response).to have_http_status(:ok)
    signal = RecommendationVisit.find_by!(user_id: member.id, post_id: post_record.id)
    expect(signal.recommended_at).to be_nil
    expect(RecommendationVisit.where(user_id: other_user.id)).to be_empty

    get post_path(post_record, from_recommendation: RecommendationVisit.token(member, post_record))
    expect(signal.reload.recommended_at).to be_present
    expect(RecommendationVisit.count).to eq(1)
  end

  it "learns from short and long views while keeping the signal tied to its signed-in viewer" do
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    short = make_post("artist:quick_artist highway")
    long = make_post("artist:engaged_artist woodland")
    sign_in_as member
    tokens = [short, long].map do |work|
      get catalog_post_path(work)
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body).at_css("#image-container")["data-dwell-token"]
    end
    post recommendation_dwell_path, params: { token: tokens[1], milliseconds: 130_000 }, as: :json
    expect(response).to have_http_status(:unprocessable_content)

    travel 30.seconds do
      [[tokens[0], 900], [tokens[1], 20_000], [tokens[1], 500]].each do |token, milliseconds|
        post recommendation_dwell_path, params: { token: token, milliseconds: milliseconds }, as: :json
        expect(response).to have_http_status(:no_content)
      end
      profile = CurrentUser.scoped(member) { RecommendationProfile.new(member) }
      expect(profile.authors["quick_artist"]).to eq(0)
      expect(profile.authors["engaged_artist"]).to be > 1
      expect(RecommendationVisit.find_by!(user_id: member.id, post_id: long.id).dwell_ms).to eq(20_000)

      sign_in_as create(:user)
      post recommendation_dwell_path, params: { token: tokens[1], milliseconds: 22_000 }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  it "retrieves multi-tag candidates and ranks them ahead of one-tag matches" do
    sign_in_as member
    liked = make_post("woodland mountains")
    single = make_post("woodland")
    overlap = make_post("woodland mountains")
    Favorite.create!(user: member, post: liked)
    allow(Post).to receive(:tag_match).with(any_args).and_return(Post.where(id: [liked.id, single.id]))
    expect(Post).to receive(:tag_match)
      .with("mountains woodland order:created", free_tags_count: 3).and_return(Post.where(id: overlap.id))

    get recommendations_path
    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).css(".posts-container article.thumbnail").pluck("data-id").map(&:to_i))
      .to eq([overlap.id, single.id])
  end

  it "treats repeated short views across days as a mild topic signal" do
    works = Array.new(3) { make_post("artist:quick_artist highway") }
    days = [2.days.ago, 1.day.ago, 1.day.ago]
    works.zip(days).each do |work, seen_at|
      RecommendationVisit.create!(user_id: member.id, post_id: work.id, seen_at: seen_at,
                                  dwell_on: seen_at.utc.to_date, dwell_ms: 900)
    end
    profile = CurrentUser.scoped(member) { RecommendationProfile.new(member) }
    expect(profile.tags["highway"]).to be_negative
    expect(profile.authors["quick_artist"]).to eq(0)
  end

  it "discovers a work independently saved by two users who also saved a seed" do
    seed = make_post("woodland")
    discovery = make_post("highway")
    similar = create_list(:user, 2)
    similar.each do |user|
      Favorite.create!(user: user, post: seed)
      Favorite.create!(user: user, post: discovery)
    end
    expect(RecommendationDiscovery.from_favorites(member.id, [seed.id])).to eq(discovery.id => 2)
  end

  it "discounts older views even outside the history used to build preferences" do
    unseen = make_post("woodland")
    seen = make_post("woodland")
    RecommendationVisit.create!(user_id: member.id, post_id: seen.id, seen_at: 210.days.ago)

    profile = CurrentUser.scoped(member) { RecommendationProfile.new(member) }
    expect(profile.rank([seen, unseen])).to eq([unseen, seen])
  end

  it "brings a high-scoring classic into the cold-start first page" do
    sign_in_as member
    stub_const("RecommendationsController::PAGE_SIZE", 4)
    recent = Array.new(4) { make_post("woodland") }
    classic = make_post("highway")
    classic.update_columns(created_at: 1.year.ago)
    allow(Post).to receive(:tag_match).and_return(Post.where(id: recent.map(&:id)))
    allow(Post).to receive(:tag_match).with(/date:<.* order:score/, free_tags_count: 2)
                                      .and_return(Post.where(id: classic.id))

    get recommendations_path
    follow_redirect!
    ids = Nokogiri::HTML(response.body).css(".posts-container article.thumbnail").pluck("data-id").map(&:to_i)
    expect(ids.length).to eq(4)
    expect(ids.last).to eq(classic.id)
  end

  it "increases weights for a recommended favorite, learns search tags and subtracts downvotes" do
    liked = make_post("artist:positive_artist woodland")
    disliked = make_post("artist:negative_artist highway")
    Tag.find_or_create_by!(name: "mountains")
    RecommendationSearch.record!(member, "mountains -highway rating:s")
    RecommendationSearch.record!(member, "mountains")
    expect(RecommendationSearch.where(user_id: member.id).where("hits > 0").pluck(:tag_name, :hits)).to eq([["mountains", 1]])
    RecommendationVisit.record!(member, liked, RecommendationVisit.token(member, liked))
    Favorite.create!(user: member, post: liked)
    PostVote.insert_all!([{ user_id: member.id, post_id: disliked.id, score: -1 }])

    profile = CurrentUser.scoped(member) { RecommendationProfile.new(member) }
    expect(profile.authors["positive_artist"]).to be > RecommendationProfile::FAVORITE_WEIGHT
    expect(profile.authors["negative_artist"]).to be < 0
    expect(profile.tags["mountains"]).to be > 0
  end

  it "lowers tag affinity after repeated exclusions without counting refreshes or metatags" do
    Tag.find_or_create_by!(name: "woodland")
    sign_in_as member
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    allow(Post).to receive(:tag_match).and_return(Post.none)

    2.times { get posts_path(tags: "-woodland -rating:e -unknown*") }
    signal = RecommendationSearch.find_by!(user_id: member.id, tag_name: "woodland")
    expect(signal).to have_attributes(hits: 0, excluded_hits: 1)
    expect(RecommendationProfile.new(member).tags["woodland"]).to eq(0)

    travel 6.minutes do
      get posts_path(tags: "-woodland", page: 2)
      expect(signal.reload.excluded_hits).to eq(1)
      get posts_path(tags: "-woodland")
      expect(response).to have_http_status(:ok)
      expect(signal.reload.excluded_hits).to eq(2)
      expect(RecommendationProfile.new(member).tags["woodland"]).to be_negative
      expect(RecommendationProfile.new(create(:user)).tags["woodland"]).to eq(0)
      expect(RecommendationSearch.where(user_id: member.id).pluck(:tag_name)).to eq(["woodland"])
    end
  end
end
