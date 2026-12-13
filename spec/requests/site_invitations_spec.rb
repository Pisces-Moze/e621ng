# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Public browsing and safe mode invitations" do
  let(:admin) { create(:admin_user) }

  def registration(name)
    { user: { name: name, email: "#{name}@example.com", password: "hexerade", password_confirmation: "hexerade" } }
  end

  before do
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    allow(Danbooru.config.custom_configuration).to receive_messages(
      enable_turnstile?: false, enable_sock_puppet_validation?: false, enable_email_verification?: false
    )
  end

  it "allows guest browsing but keeps account operations private" do
    [root_path, posts_path, novels_path, new_session_path, new_user_path, terms_of_use_path].each do |path|
      get path
      expect(response).to have_http_status(:ok), "#{path} returned #{response.status}"
    end
    get posts_path(format: :json), params: { safe_mode: "0" }
    expect(response).to have_http_status(:ok)
    get settings_users_path
    expect(response).to redirect_to(new_session_path(url: settings_users_path))
    get "/data/preview/untrusted.jpg"
    expect(response).to have_http_status(:forbidden)
  end

  it "asks guests to sign in for recommendations but rejects P6 endpoints and assets" do
    get root_path
    links = Nokogiri::HTML(response.body).css(".home-recommendations").map { |link| link["href"] }
    expect(links).to eq([recommendations_path, recommendations_novels_path].map { |path| new_session_path(url: path) })

    get novels_path
    expect(Nokogiri::HTML(response.body).css("a.nvx-navlink").map { |link| link["href"] }).to include(new_session_path(url: recommendations_novels_path))
    get posts_path
    expect(Nokogiri::HTML(response.body).at_css("#nav-p6")).to be_nil

    [p6_path, p6_feed_path, p6_comments_path(1), p6_annotations_path(1), p6_profile_path(1), p6_search_path, p6_inbox_path].each do |path|
      get path, headers: { "Accept" => "text/html" }
      expect(response).to have_http_status(:unauthorized), "#{path} returned #{response.status}"
    end
    get "/internal/site-file-access", headers: { "X-Site-Original-URI" => "/p6-douyin/feed.js" }
    expect(response).to have_http_status(:forbidden)

    sign_in_as create(:user)
    get p6_path
    expect(response).to have_http_status(:ok)
    get "/internal/site-file-access", headers: { "X-Site-Original-URI" => "/p6-douyin/feed.js" }
    expect(response).to have_http_status(:no_content)
  end

  it "allows only admins to manage invitations and only reveals the issued code once" do
    sign_in_as create(:user), reauthenticated: true
    expect { post staff_site_invitations_path }.not_to change(SiteInvitation, :count)
    expect(response).to have_http_status(:forbidden)

    sign_in_as admin, reauthenticated: true
    patch update_validity_staff_site_invitations_path, params: { validity_hours: 24 }
    expect(response).to have_http_status(:see_other)
    post staff_site_invitations_path
    expect(response).to have_http_status(:created)
    code = Nokogiri::HTML(response.body).at_css("#issued_code")["value"]
    invitation = SiteInvitation.last
    expect(invitation).to have_attributes(code_digest: Digest::SHA256.hexdigest(code), created_by: admin)
    expect(invitation.expires_at).to be_within(5.seconds).of(24.hours.from_now)

    get staff_site_invitations_path
    expect(response.body).to include("未使用")
    expect(response.body).not_to include(code)
    delete staff_site_invitation_path(invitation)
    expect(invitation.reload.status).to eq(:revoked)
    get staff_site_invitations_path
    expect(response.body).not_to include(invitation.code_hint)
  end

  it "registers without a code and blocks a second registration from the same IP for one day" do
    allow(Danbooru.config.custom_configuration).to receive(:enable_sock_puppet_validation?).and_return(true)
    travel_to 2.days.from_now do
      expect { post users_path, params: registration("first_public_signup") }.to change(User, :count).by(1)
      expect(User.find_by!(name: "first_public_signup")).to be_enable_safe_mode
      delete session_path
      expect { post users_path(format: :json), params: registration("second_public_signup") }.not_to change(User, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  it "redeems a code when turning safety off and enforces admin revocation on the next request" do
    member = create(:user, enable_safe_mode: true)
    code = SiteInvitation.issue!(admin)
    invitation = SiteInvitation.last
    protected_post = CurrentUser.scoped(member) { create(:post, rating: "q") }
    media = { "X-Site-Original-URI" => "/data/preview/#{protected_post.md5}.jpg" }
    make_session(member)
    get settings_users_path
    expect(response.body).to include('popovertarget="safe-mode-invitation"')

    patch user_path(member, format: :json), params: { user: { enable_safe_mode: "0" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(member.reload).to be_enable_safe_mode
    expect(invitation.reload.status).to eq(:available)

    patch user_path(member), params: { invite_code: code, user: { enable_safe_mode: "0" } }
    expect(member.reload).not_to be_enable_safe_mode
    expect(invitation.reload.used_by).to eq(member)
    get "/internal/site-file-access", headers: media
    expect(response).to have_http_status(:no_content)

    delete session_path
    make_session(admin)
    delete staff_site_invitation_path(invitation)
    expect(invitation.reload.status).to eq(:revoked)

    delete session_path
    make_session(member)
    get "/internal/site-file-access", headers: media, params: { safe_mode: "0" }
    expect(response).to have_http_status(:forbidden)
  end

  it "recognizes the invite already used by a registered account" do
    member = create(:user)
    SiteInvitation.issue!(admin)
    SiteInvitation.last.update!(used_at: 2.days.ago, used_by: member, expires_at: 1.day.ago)
    expect(SiteInvitation.safe_mode_authorized?(member)).to be(true)
  end

  it "keeps cached originals private when upstream stops returning anonymous media URLs" do
    checksum = "f" * 32
    payload = { "id" => 1234567, "rating" => "s", "file" => {
      "md5" => checksum, "url" => "https://static1.e621.net/data/ff/ff/#{checksum}.jpg"
    } }
    row = UpstreamMirrorPost.ingest([payload], observed_at: 2.minutes.ago).first
    expect(row).not_to be_hidden_from_guests
    url = row.original_url
    payload["file"]["url"] = nil
    row = UpstreamMirrorPost.ingest([payload]).first
    expect(row).to be_hidden_from_guests
    expect(row.original_url).to eq(url)
  end

  it "authorizes native images according to the active account and post visibility" do
    member = create(:user)
    post_record = CurrentUser.scoped(member) { create(:post, rating: "s") }
    uri = "/data/preview/#{post_record.md5}.jpg"
    get "/internal/site-file-access", headers: { "X-Site-Original-URI" => uri }
    expect(response).to have_http_status(:no_content)
    post_record.hide_from_anonymous = true
    post_record.update_columns(bit_flags: post_record.bit_flags)
    get "/internal/site-file-access", headers: { "X-Site-Original-URI" => uri }
    expect(response).to have_http_status(:forbidden)
    sign_in_as member
    get "/internal/site-file-access", headers: { "X-Site-Original-URI" => uri }
    expect(response).to have_http_status(:no_content)
    post_record.update_columns(is_deleted: true)
    get "/internal/site-file-access", headers: { "X-Site-Original-URI" => uri }
    expect(response).to have_http_status(:forbidden)
    get "/internal/site-file-access", headers: { "X-Site-Original-URI" => "/data/staff_files/example.png?uid=#{member.id}" }
    expect(response).to have_http_status(:forbidden)
  end
end
