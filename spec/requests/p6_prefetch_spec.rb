# frozen_string_literal: true

require "rails_helper"

RSpec.describe "p6+ prefetched media" do
  include_context "as member"

  it "allows private in-memory media without making the page publicly cacheable" do
    sign_in_as CurrentUser.user
    get p6_path
    expect(response).to have_http_status(:ok)
    policy = response.headers.fetch("Content-Security-Policy")
    expect(policy).to match(/img-src[^;]*blob:/)
    expect(policy).to match(/media-src[^;]*blob:/)
    expect(response.headers.fetch("Cache-Control")).to include("no-store")
  end
end
