# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorMediaScanJob do
  let(:md5) { "a" * 32 }

  it "records a missing CDN file without archiving a work that remains in the index" do
    mirror = UpstreamMirrorPost.create!(upstream_id: 777, upstream_state: "available", md5: md5, file_ext: "png",
      original_url: "https://static1.e926.net/data/aa/aa/#{md5}.png")
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, pause_remaining: 0, new: client)
    allow(client).to receive(:probe_media).and_raise(UpstreamMirror::Client::Missing, "HTTP 404")
    allow(client).to receive(:post).with(777).and_return({ "id" => 777, "file" => { "md5" => md5, "url" => mirror.original_url } })

    described_class.new.perform

    expect(mirror.reload).to have_attributes(upstream_state: "available", public_number: "777", media_check_error: "HTTP 404")
    expect(mirror.media_health.dig("original", "state")).to eq("missing")
  end

  it "records metadata verification errors and retries without changing archive state" do
    mirror = UpstreamMirrorPost.create!(upstream_id: 777, upstream_state: "available", md5: md5, file_ext: "png",
      original_url: "https://static1.e926.net/data/aa/aa/#{md5}.png")
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, pause_remaining: 0, new: client)
    allow(client).to receive(:probe_media).and_raise(UpstreamMirror::Client::Missing, "HTTP 404")
    allow(client).to receive(:post).with(777).and_raise(UpstreamMirror::Client::Unavailable, "API offline")

    freeze_time do
      described_class.new.perform
      expect(mirror.reload).to have_attributes(upstream_state: "available", media_check_error: "API offline",
                                               media_check_attempts: 1, media_check_at: 1.minute.from_now)
    end
  end
end
