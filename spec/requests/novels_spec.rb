# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Novels" do
  let(:author) { create(:user) }
  let(:reader) { create(:user) }
  let(:reviewer) { create(:admin_user) }
  let(:draft) { { title: "林间故事", synopsis: "旅行记", body: "## 第一章\n你好\n## 第二章\n再见",
                  tags: "woodland", tags_genre: "冒险", tags_species: "ＷＯＬＦ，wolf", content_rating: "s" } }

  it "lets an author restrict a published novel to signed-in readers" do
    book = Novel.create!(author: author)
    book.save_draft!(draft.stringify_keys, version: book.lock_version, upload: nil, submit: true)
    book.review!(reviewer, version: book.lock_version, approve: true, note: nil)
    get novel_path(book)
    expect(response).to have_http_status(:ok)

    make_session(author)
    get edit_novel_path(book)
    expect(response.body).to include("允许访客浏览")
    post autosave_beacon_novel_path(book), params: { novel: { guest_readable: "0", lock_version: book.lock_version }.to_json }
    expect(response).to have_http_status(:no_content)
    expect(book.reload).to have_attributes(guest_readable: false, review_status: "published")
    get novel_path(book)
    expect(response).to have_http_status(:ok)
    delete session_path

    get novels_path(q: draft[:title])
    expect(response.body).to include("1 部小说需要登录")
    expect(response.body).not_to include(draft[:synopsis])
    get novels_path(q: "无关词")
    expect(response.body).not_to include("1 部小说需要登录")
    [novel_path(book), read_novel_path(book, chapter: 1), cover_novel_path(book)].each do |path|
      get path
      expect(response).to have_http_status(:not_found)
    end

    make_session(author)
    patch novel_path(book, format: :json), params: { novel: { guest_readable: "1", lock_version: book.lock_version } }
    expect(response).to have_http_status(:ok)
    delete session_path
    get novel_path(book)
    expect(response).to have_http_status(:ok)
  end

  it "allows only admins to approve their own pending novel and restores a deleted book" do
    book = Novel.create!(author: author)
    book.save_draft!(draft.stringify_keys, version: book.lock_version, upload: nil, submit: true)
    sign_in_as author
    post approve_novel_path(book), params: { lock_version: book.lock_version }
    expect(response).not_to redirect_to(novel_path(book))
    expect(book.reload.review_status).to eq("pending")

    own = Novel.create!(author: reviewer)
    own.save_draft!(draft.stringify_keys, version: own.lock_version, upload: nil, submit: true)
    sign_in_as reviewer, reauthenticated: true
    post approve_novel_path(own), params: { lock_version: own.lock_version - 1 }
    expect(own.reload.review_status).to eq("pending")
    post approve_novel_path(own), params: { lock_version: own.lock_version }
    expect(response).to redirect_to(novel_path(own))
    expect(own.reload.reviews.where(action: "approve").sole.reviewer).to eq(reviewer)

    delete novel_path(own)
    expect(Novel.find_by(id: own.id)).to be_nil
    expect(Novel.with_deleted.find(own.id).deleted_at).to be_present
    patch staff_deleted_novel_path(own)
    expect(response).to redirect_to(staff_deleted_novels_path)
    expect(Novel.readable.find(own.id).published_at).to be_present
  end

  it "renders Markdown previews and reports stale leave-page saves without replacing the draft" do
    sign_in_as author
    book = Novel.create!(author: author)
    post preview_novel_path(book), params: "null", headers: { "CONTENT_TYPE" => "application/json" }
    expect(response).to have_http_status(:unprocessable_content)
    post preview_novel_path(book), params: {
      synopsis: "**简介**", chapters: [{ id: "a" * 32, title: "第一章", markdown: "# 开始" }],
    }, as: :json
    expect(response.parsed_body["synopsis_html"]).to include("<strong>简介</strong>")
    expect(response.parsed_body["chapters"].first["html"]).to include("<h1>开始</h1>")

    post autosave_beacon_novel_path(book), params: { novel: { title: "已保存", lock_version: book.lock_version }.to_json }
    expect(response).to have_http_status(:no_content)
    post autosave_beacon_novel_path(book), params: { novel: { title: "过期", lock_version: book.reload.lock_version - 1 }.to_json }
    expect(response).to have_http_status(:conflict)
    expect(book.reload.draft["title"]).to eq("已保存")
  end

  it "keeps drafts and covers private, reviews a stable revision and records unique readers and ratings" do
    get novels_path
    expect(response).to have_http_status(:ok)
    sign_in_as author
    post novels_path
    book = Novel.find_by!(author: author)
    expect(response).to redirect_to(edit_novel_path(book))
    get edit_novel_path(book)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("novel-editor")

    patch novel_path(book, format: :json), params: { novel: draft.merge(lock_version: book.lock_version) }, as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["version"]).to eq(book.reload.lock_version)
    patch novel_path(book, format: :json), params: { novel: { lock_version: 0, title: "旧版本" } }, as: :json
    expect(response).to have_http_status(:conflict)

    patch novel_path(book, format: :json), params: { submit: "review", novel: { lock_version: book.lock_version, tags: "rating:s" } }, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]).to include("无效标签")
    Dir.mktmpdir do |directory|
      cover = File.join(directory, "cover.png")
      _, _, status = ExternalCommand.run(Danbooru.config.vips_path, "black", cover, "600", "800", timeout: 10)
      expect(status.success?).to be(true)
      patch novel_path(book), params: { submit: "review", novel: { lock_version: book.lock_version,
        cover: Rack::Test::UploadedFile.new(cover, "image/png") } }
      expect(response).to have_http_status(:see_other)
    end
    expect(book.reload.review_status).to eq("pending")

    sign_in_as reader
    [novel_path(book), cover_novel_path(book), draft_cover_novel_path(book), edit_novel_path(book)].each do |path|
      get path
      expect(response).to have_http_status(:not_found)
    end
    get staff_novel_reviews_path
    expect(response).not_to have_http_status(:ok)

    sign_in_as reviewer, reauthenticated: true
    get staff_novel_reviews_path
    expect(response).to have_http_status(:ok)
    get staff_novel_review_path(book)
    expect(response).to have_http_status(:ok)
    patch staff_novel_review_path(book), params: { decision: "approve", lock_version: book.lock_version }
    expect(response).to redirect_to(staff_novel_reviews_path)
    expect(book.reload.published_data["title"]).to eq("林间故事")
    expect(book.tag_groups).to eq("general" => ["woodland"], "genre" => ["冒险"], "species" => ["wolf"])

    sign_in_as reader
    get cover_novel_path(book)
    expect(response.media_type).to eq("image/png")
    get recommendations_novels_path(tag: "ＷＯＬＦ", category: "species")
    expect(response).to have_http_status(:ok)
    destination = Nokogiri::HTML(response.body).at_css(".nvx-card h3 a")["href"]
    expect(destination).to include("from_recommendation")
    impression = NovelRecommendationImpression.find_by!(novel: book, user: reader)
    expect(impression.clicked_at).to be_nil
    get destination, headers: { "Sec-Purpose" => "prefetch" }
    expect(impression.reload.clicked_at).to be_nil
    get destination
    expect(impression.reload.clicked_at).to be_present
    reader_link = Nokogiri::HTML(response.body).css(".nvx-chapters a").last["href"]
    get reader_link
    expect(response.body).to include("再见")
    put rate_novel_path(book), params: { rating: 5, chapter: 2 }
    expect(response).to redirect_to(read_novel_path(book, chapter: 2))
    expect(NovelEngagement.stats([book.id]).fetch(book.id)).to eq([1, 1, 5])
    expect(NovelEngagement.find_by!(novel: book, user: reader).recommended_at).to be_present
    [novels_path(sort: "reads"), novels_path(sort: "rating"), novels_path(tag: "woodland"),
     novels_path(tag: "wolf", category: "species")].each do |path|
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("林间故事")
    end
    get recommendations_novels_path
    expect(Nokogiri::HTML(response.body).css(".nvx-card")).to be_empty
    get novels_path(tag: "wolf", category: "character")
    expect(response.body).not_to include("林间故事")
    profile = NovelRecommendations.new(reader).weights
    expect(profile[:topics][["species", "wolf"]]).to be > 0
    expect(profile[:topics][["character", "wolf"]]).to eq(0)

    sign_in_as reviewer, reauthenticated: true
    get staff_admin_dashboard_path(section: "novels", account: reader.name)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("物种 · wolf", "小说评分分布", "小说标签权重")
    expect(response.body).to include("推荐曝光（近 7 天）", "推荐点击率（近 7 天）")
    expect(response.body).not_to include("缓存盘容量")
    get staff_admin_dashboard_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("本站作品标签引用数", "缓存盘容量", "站务公告")

    sign_in_as author
    published_cover_id = book.published_cover_id
    patch novel_path(book), params: { submit: "review", novel: draft.merge(title: "未公开新版", lock_version: book.lock_version, remove_cover: "1") }
    expect(book.reload.review_status).to eq("pending")
    expect(book.draft_cover_id).to be_nil
    expect(book.published_cover_id).to eq(published_cover_id)
    sign_in_as reviewer, reauthenticated: true
    patch staff_novel_review_path(book), params: { decision: "reject", note: "请补充正文。", lock_version: book.lock_version }
    expect(book.reload.review_status).to eq("rejected")
    expect(book.published_data["title"]).to eq("林间故事")
  end

  it "publishes rich chapters and keeps comments, favorites and tag records within the novel catalogue" do
    sign_in_as author
    post novels_path
    book = Novel.find_by!(author: author)
    first = { id: "a" * 32, title: "第一章", html: '<p><strong>开始</strong><img src="x" onerror="test"></p>' }
    last = { id: "b" * 32, title: "第二章", html: "<blockquote><p>结尾</p></blockquote>" }
    patch novel_path(book, format: :json), params: {
      novel: draft.except(:body).merge(lock_version: book.lock_version, chapters_json: [first, last].to_json),
    }, as: :json
    expect(response).to have_http_status(:ok)
    expect(book.reload.draft["chapters"].first["html"]).to eq("<p><strong>开始</strong></p>")
    expect(NovelTag.where(name: "wolf")).to be_empty
    patch novel_path(book), params: { submit: "review", novel: { lock_version: book.lock_version, chapters_json: [last, first].to_json } }
    expect(book.reload.review_status).to eq("pending")
    sign_in_as reviewer, reauthenticated: true
    get staff_novel_review_path(book)
    expect(response).to have_http_status(:ok)
    patch staff_novel_review_path(book), params: { decision: "approve", lock_version: book.lock_version }
    expect(book.reload.novel_tags.pluck(:name)).to include("wolf", "冒险")

    sign_in_as reader
    get read_novel_path(book, chapter: 1)
    expect(response.body).to include("<blockquote><p>结尾</p></blockquote>")
    entry = NovelEngagement.find_by!(novel: book, user: reader)
    expect(entry.chapters_read).to eq([last[:id]])
    single_chapter_weight = CurrentUser.scoped(reader) { NovelRecommendations.new(reader).weights[:authors][author.id] }
    get read_novel_path(book, chapter: first[:id]), headers: { "Sec-Purpose" => "prefetch" }
    expect(entry.reload.chapters_read).to eq([last[:id]])
    get read_novel_path(book, chapter: first[:id])
    expect(response.body).to include("<strong>开始</strong>")
    expect(entry.reload.chapters_read).to eq([last[:id], first[:id]])
    get read_novel_path(book, chapter: 2)
    expect(entry.reload.chapters_read).to eq([last[:id], first[:id]])
    multi_chapter_weight = CurrentUser.scoped(reader) { NovelRecommendations.new(reader).weights[:authors][author.id] }
    expect(multi_chapter_weight).to be > single_chapter_weight
    get read_novel_path(book, chapter: 1)
    expect(entry.reload.chapters_read).to eq([first[:id], last[:id]])
    put reaction_novel_path(book), params: { value: 1 }
    expect(response).to have_http_status(:see_other)
    put favorite_novel_path(book)
    get favorites_novels_path
    follow_redirect!
    expect(response.body).to include("林间故事")
    post comments_novel_path(book), params: { body: "<b> 留言</b>" }
    expect(response).to have_http_status(:see_other)
    message = book.comments.sole
    get read_novel_path(book, chapter: 1)
    expect(response.body).to include("&lt;b&gt; 留言&lt;/b&gt;")
    get novel_tags_path(category: "species")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("wolf")
    get novel_tags_path(format: :json, category: "character", q: "wolf")
    expect(response.parsed_body).to eq([])
    get mine_novels_path(tab: "comments")
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("novel-comment-#{message.id}")
    sign_in_as author
    get writer_zone_novels_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("进入工作台", "最近编辑")
    get mine_novels_path(tab: "works", status: book.review_status, q: "林间")
    expect(response.body).to include(edit_novel_path(book))
    get mine_novels_path(tab: "data")
    expect(response.body).to include("1 位读者", "1 次收藏", "1 条评论")
    get mine_novels_path(tab: "comments")
    expect(response.body).to include("novel-comment-#{message.id}", "林间故事", "&lt;b&gt; 留言&lt;/b&gt;")
    sign_in_as reader
    put reaction_novel_path(book), params: { value: -1 }
    expect(NovelRecommendations.new(reader).results).not_to include(book)
    delete favorite_novel_path(book)
    expect(NovelEngagement.find_by!(user: reader, novel: book).favorited_at).to be_nil
    sign_in_as author
    delete comment_novel_path(book, comment_id: message.id)
    expect(response).to have_http_status(:forbidden)
    sign_in_as reader
    delete comment_novel_path(book, comment_id: message.id)
    expect(book.comments).to be_empty
  end

  it "lets reviewers correct the rating and honors content filters, safe mode and activity sorting" do
    safe = Novel.create!(author: author)
    safe.save_draft!(draft.merge(title: "安全故事").stringify_keys, version: safe.lock_version, upload: nil, submit: true)
    safe.review!(reviewer, version: safe.lock_version, approve: true, note: "")
    restricted = Novel.create!(author: author)
    restricted.save_draft!(draft.merge(title: "另一本书", tags: "novel_only_tag").stringify_keys,
                           version: restricted.lock_version, upload: nil, submit: true)
    restricted.review!(reviewer, version: restricted.lock_version, approve: true, note: "", content_rating: "e")
    expect(restricted.published_rating).to eq("e")

    sign_in_as reader
    put favorite_novel_path(safe)
    post comments_novel_path(safe), params: { body: "喜欢" }
    %w[favorites hot reads comments oldest rating].each do |sort|
      get novels_path(sort: sort)
      expect(response).to have_http_status(:ok)
      if %w[favorites hot comments].include?(sort)
        expect(Nokogiri::HTML(response.body).css(".nvx-card h3").map(&:text).first).to eq("安全故事")
      end
    end
    get novels_path(rating: "e", q: "另一本")
    expect(response.body).to include("另一本书")
    expect(response.body).not_to include("安全故事")
    filter = Nokogiri::HTML(response.body).at_css("details.novel-filter-options")
    expect(filter["open"]).to be_nil
    ratings = filter.css(".rating-toggle input[name='rating']")
    expect(ratings.pluck("value")).to eq(["", "s", "q", "e"])
    expect(ratings.find { |option| option.key?("checked") }["value"]).to eq("e")

    allow(CurrentSite).to receive(:safe_mode?).and_return(true)
    [novels_path(rating: "e"), recommendations_novels_path, novel_tags_path].each do |path|
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("另一本书", "novel_only_tag")
      expect(response.body).not_to include('id="novel-filter-rating-e"')
    end
    [novel_path(restricted), cover_novel_path(restricted)].each do |path|
      get path
      expect(response).to have_http_status(:not_found)
    end
    put favorite_novel_path(restricted)
    expect(response).to have_http_status(:not_found)
  end

  it "samples another batch without recycling recent impressions or read books" do
    books = (1..28).map do |i|
      Novel.create!(author: author, published_at: i.days.ago, published_rating: "s", review_status: "published",
                    published_data: { title: "书 #{i}", tags: ["连载"] })
    end
    NovelEngagement.create!(novel: books.first, user: reader, chapters_read: ["chapter"], favorited_at: Time.current)
    sign_in_as reader
    get recommendations_novels_path, headers: { "Purpose" => "prefetch" }
    expect(NovelRecommendationImpression.where(user: reader)).to be_empty
    get recommendations_novels_path
    first_batch = NovelRecommendationImpression.where(user: reader)
    first_ids = first_batch.pluck(:novel_id)
    expect(first_ids.size).to eq(24)
    expect(first_ids).not_to include(books.first.id)
    other_batch = Nokogiri::HTML(response.body).css("a").find { |link| link.text.strip == "换一批" }["href"]
    get other_batch
    expect(first_batch.where.not(novel_id: first_ids).pluck(:novel_id)).to match_array(books.map(&:id) - first_ids - [books.first.id])
    expect(response.body).not_to include("换一批")
    get other_batch
    expect(first_batch.count).to eq(27)
  end

  it "uses older highly saved books for cold start and ranks focused tag matches ahead of stuffed matches" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    published = { author_id: author.id, published_at: 2.days.ago, published_rating: "s", review_status: "published" }
    Novel.insert_all!((1..73).map { |i| published.merge(published_data: { title: "新书 #{i}" }) })
    archive = Novel.create!(published.merge(published_at: 1.year.ago, published_data: { title: "人气旧作" }))
    5.times do
      NovelEngagement.create!(user: create(:user), novel: archive, rating: 5, favorited_at: Time.current)
    end
    expect(NovelRecommendations.new(reader).results(limit: 1, seed: "123")).to eq([archive])

    book_attrs = published.merge(author_id: create(:user).id)
    source = Novel.create!(book_attrs.merge(published_data: { title: "阅读历史", tags: ["冒险"] }))
    focused = Novel.create!(book_attrs.merge(published_data: { title: "高相关", tags: ["冒险"] }))
    stuffed = Novel.create!(book_attrs.merge(published_data: { title: "低相关", tags: ["冒险"] + (1..10).map { |i| "无关#{i}" } }))
    NovelEngagement.create!(user: reader, novel: source, read_at: Time.current, rating: 5, rated_at: Time.current)
    NovelRecommendations.invalidate_profile(reader.id)
    scope = Novel.readable.where(id: [focused.id, stuffed.id, source.id])
    expect(NovelRecommendations.new(reader).results(scope: scope, seed: "123")).to eq([focused, stuffed])
  end
end
