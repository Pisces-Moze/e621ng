# frozen_string_literal: true

require "rails_helper"

RSpec.describe "P6 site integration" do
  include_context "as member"

  before do
    allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index)
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
  end

  it "shows only the current user's mail and updates the shared unread total" do
    reader = CurrentUser.user
    sender = create(:user)
    stranger = create(:user)
    received = create(:dmail, owner: reader, to: reader, from: sender, title: "测试私信", is_read: false)
    other = create(:dmail, owner: stranger, to: stranger, from: sender, is_read: false)
    sign_in_as reader

    get "/p6/inbox/count", as: :json
    expect(response.parsed_body).to eq("unread" => 1)
    get p6_inbox_path(q: "测试"), as: :json
    expect(response.parsed_body.fetch("messages").pluck("id")).to eq([received.id])
    get p6_inbox_message_path(other), as: :json
    expect(response).to have_http_status(:not_found)
    put p6_inbox_read_path(other), as: :json
    expect(response).to have_http_status(:not_found)
    get p6_inbox_message_path(received), as: :json
    expect(response.parsed_body).to include("unread" => true, "name" => sender.pretty_name)
    put p6_inbox_read_path(received), as: :json
    expect(response.parsed_body).to eq("unread" => 0)
    expect(received.reload.is_read?).to be true
  end

  it "uses the submitted site tag query as supplied and returns full playable items" do
    reader = CurrentUser.user
    work = create(:post, rating: "s")
    query = "fox -dog order:score"
    search = double("search")
    expect(Post).to receive(:tag_match).with(query).and_return(search)
    expect(search).to receive(:paginate).with(1, limit: 24, search_count: false, includes: [:uploader, :upstream_mirror_post]).and_return(Danbooru::Paginator::PaginatedArray.new([work], pagination_mode: :numbered, current_page: 1, records_per_page: 24, total_count: 1))
    sign_in_as reader
    get p6_search_path(q: query, format: :json), as: :json
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch("items").sole).to include("aweme_id" => work.id.to_s)
  end

  it "validates short-video playback tokens and retains the strongest real duration for the day" do
    reader = CurrentUser.user
    work = create(:post, rating: "s")
    work.update_columns(file_ext: "webm", duration: 10)
    token = P6VideoView.token(reader, work)
    sign_in_as reader
    travel 6.seconds do
      post p6_watch_video_path(work), params: { token: token, milliseconds: 3500 }, as: :json
      expect(response).to have_http_status(:no_content)
      post p6_watch_video_path(work), params: { token: token, milliseconds: 1000 }, as: :json
      expect(P6VideoView.find_by!(user_id: reader.id, post_id: work.id).played_ms).to eq(3500)
      post p6_watch_video_path(work), params: { token: token, milliseconds: 30000 }, as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end
    expect(P6VideoView.engagement(1800, 2)).to eq(:skip)
    expect(P6VideoView.engagement(2000, 2)).to eq(:complete)
    expect(P6VideoView.engagement(3000, 40)).to eq(:brief)
    expect(P6VideoView.engagement(7000, 40)).to eq(:valid)
    expect(P6VideoView.engagement(18000, 40)).to eq(:long)
  end
end
