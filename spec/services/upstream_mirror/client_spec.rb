# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirror::Client do
  it "uses the configured HTTP proxy only for e621 API requests" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("UPSTREAM_MIRROR_API_PROXY").and_return("http://mirror-api-proxy:7890")
    client = described_class.new

    expect(client.send(:proxy_arguments, :api)).to eq(["mirror-api-proxy", 7890, nil, nil])
    expect(client.send(:proxy_arguments, :media)).to eq([nil])
  end

  describe ".media_url" do
    let(:path) { "/data/preview/c9/34/c934662baeda3a72a34bd9535a77552a.jpg" }

    it "keeps the media path and migrates the e621 host to e926" do
      expect(described_class.media_url("https://static1.e621.net#{path}")).to eq("https://static1.e926.net#{path}")
    end

    it "rejects foreign hosts and URLs outside the upstream media path" do
      expect(described_class.media_url("https://static1.e621.net.example.org#{path}")).to be_nil
      expect(described_class.media_url("https://static1.e621.net/posts/42")).to be_nil
    end
  end
end
