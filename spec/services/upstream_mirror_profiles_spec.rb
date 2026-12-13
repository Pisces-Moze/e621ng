# frozen_string_literal: true
require "rails_helper"

RSpec.describe "upstream user avatar identity", type: :request do
  include ViewComponent::TestHelpers
  include_context "as member"
  before do
    allow_any_instance_of(DocumentStore::InstanceMethodProxy).to receive(:update_index)
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
  end

  it "stores upstream avatar references separately from local artwork IDs and renders ordinary avatars" do
    local = create(:post, rating: "s")
    ids = UpstreamMirror::ShadowUsers.resolve([{ "id" => 838_001, "name" => "Remote artist",
      "avatar_id" => local.id, "has_cropped_avatar" => true, "updated_at" => "2026-12-01T00:00:00Z" }], authoritative: true)
    user = User.find(ids.fetch(838_001))
    expect(user.avatar_id).to be_nil
    expect(user.upstream_profile).to include("avatar_id" => local.id, "has_cropped_avatar" => true)
    expect(UserAvatarUrlCache.get(user).last).to start_with("/users/#{user.id}/avatar-image")
    component = render_inline(AvatarComponent.new(user: user))
    expect(component.css("img").first["src"]).to start_with("/users/#{user.id}/avatar-image")
    expect(component.css("article.no-render, article.placeholder")).to be_empty
  end

  it "renders an initial only when the upstream profile confirms there is no avatar" do
    user = create(:user, upstream_id: 838_002, upstream_name: "白狐",
      upstream_profile_checked_at: Time.current, upstream_profile: { "avatar_id" => nil })
    sign_in_as CurrentUser.user
    expect(UserAvatarUrlCache.get(user)).to be_nil
    expect(render_inline(AvatarComponent.new(user: user)).text.strip).to eq("白")

    get upstream_avatar_path(user.id)
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("image/svg+xml")
    expect(response.body).to include(">白</text>")
  end

  it "returns a retryable response while a configured avatar is unavailable" do
    user = create(:user, upstream_id: 838_003, upstream_profile_checked_at: Time.current,
      upstream_profile: { "avatar_id" => 551 })
    sign_in_as CurrentUser.user
    allow(UpstreamMirror::Avatars).to receive(:path_for).with(user, fetch: false).and_return(nil)

    get upstream_avatar_path(user.id)
    expect(response).to have_http_status(:service_unavailable)
    expect(response.headers["Retry-After"]).to eq("5")
    expect(response.body).to be_empty
  end
end
