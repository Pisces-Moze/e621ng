# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorCacheJob do
  let(:md5) { "a" * 32 }
  let(:original_url) { "https://static1.e926.net/data/aa/aa/#{md5}.png" }

  before do
    allow(UpstreamMirror::Client).to receive_messages(enabled?: true, pause_remaining: 0)
  end

  it "backs off after failures and records preview and original failures separately" do
    mirror = UpstreamMirrorPost.create!(upstream_id: 777, upstream_state: "available", md5: md5, file_ext: "png",
                                       original_url: original_url, preview_url: "https://static1.e926.net/data/preview/aa/aa/#{md5}.jpg")
    client = instance_double(UpstreamMirror::Client)
    allow(UpstreamMirror::Client).to receive(:new).and_return(client)
    allow(client).to receive(:media).and_raise(UpstreamMirror::Client::Unavailable, "temporary failure")
    storage = instance_double(UpstreamMirror::Storage, find: nil)
    allow(UpstreamMirror::Storage).to receive(:new).and_return(storage)
    allow(storage).to receive(:write).and_raise(UpstreamMirror::Client::Unavailable, "disk unavailable")

    freeze_time do
      described_class.new.perform(mirror.id, mirror.media_identity, "original")
      expect(mirror.reload).to have_attributes(media_attempts: 1, media_retry_at: 1.minute.from_now, media_error: "disk unavailable", preview_error: nil)
    end

    travel_to 2.minutes.from_now do
      described_class.new.perform(mirror.id, mirror.media_identity)
      expect(mirror.reload).to have_attributes(media_attempts: 2, media_retry_at: 2.minutes.from_now,
                                               preview_attempts: 1, preview_retry_at: 1.minute.from_now)
    end

    travel_to 5.minutes.from_now do
      cache = UpstreamMirror::MediaCache.new(mirror)
      allow(UpstreamMirror::MediaCache).to receive(:new).and_return(cache)
      allow(cache).to receive(:cached_asset).and_return("/cached.png")
      described_class.new.perform(mirror.id, mirror.media_identity)
      expect(mirror.reload).to have_attributes(media_attempts: 0, media_retry_at: nil, media_error: nil, preview_error: nil)
    end
  end

  it "ignores a queued job after the numbered work has changed" do
    mirror = UpstreamMirrorPost.create!(upstream_id: 777, upstream_state: "available", md5: md5, original_url: original_url)
    identity = mirror.media_identity
    replacement = UpstreamMirrorPost.ingest([{ "id" => 777, "file" => { "md5" => "b" * 32 } }]).first

    expect(UpstreamMirror::MediaCache).not_to receive(:new)
    described_class.new.perform(mirror.id, identity)
    expect(replacement.id).not_to eq(mirror.id)
    expect(mirror.reload.archive_key).to eq("archive")
  end

  it "generates a JPEG from a retained original and serves it when the upstream is gone" do
    source = Rails.root.join("spec/fixtures/files/apng_inspector/static_png.png")
    checksum = Digest::MD5.file(source).hexdigest
    mirror = UpstreamMirrorPost.create!(upstream_id: 777, upstream_state: "deleted",
                                       md5: checksum, file_ext: "png", cached_at: Time.current)
    Dir.mktmpdir do |root|
      relative = File.join("public", checksum.first(2), "#{checksum}-original.png")
      path = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(path))
      FileUtils.cp(source, path)
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      storage = UpstreamMirror::Storage.new(nil)
      allow(UpstreamMirror::Storage).to receive(:new).and_return(storage)
      allow(storage).to receive(:allocate).and_yield(root, 100_000)

      cache = UpstreamMirror::MediaCache.new(mirror)
      preview = cache.fetch_preview!
      expect(File.binread(preview, 2)).to eq("\xff\xd8".b)
      expect(cache.type(:preview)).to eq("image/jpeg")
      expect(mirror.reload.preview_cached_at).to be_present
    end
  end

  it "keeps serving the local thumbnail after a temporary e926 failure" do
    source = Rails.root.join("spec/fixtures/files/apng_inspector/static_png.png")
    checksum = Digest::MD5.file(source).hexdigest
    url = "https://static1.e926.net/data/preview/#{checksum[0, 2]}/#{checksum[2, 2]}/#{checksum}.jpg"
    mirror = UpstreamMirrorPost.create!(upstream_id: 778, upstream_state: "available",
                                       md5: checksum, file_ext: "png", preview_url: url, cached_at: Time.current)
    Dir.mktmpdir do |root|
      folder = File.join(root, "public", checksum.first(2))
      FileUtils.mkdir_p(folder)
      FileUtils.cp(source, File.join(folder, "#{checksum}-original.png"))
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      storage = UpstreamMirror::Storage.new(nil)
      allow(UpstreamMirror::Storage).to receive(:new).and_return(storage)
      allow(storage).to receive(:allocate).and_yield(root, 100_000)
      client = instance_double(UpstreamMirror::Client)
      allow(UpstreamMirror::Client).to receive(:new).and_return(client)
      expect(client).to receive(:media).with(url, preview: true).once.and_raise(UpstreamMirror::Client::Unavailable)

      cache = UpstreamMirror::MediaCache.new(mirror)
      preview = cache.fetch_preview!
      expect(File.binread(preview, 2).bytes).to eq([0xFF, 0xD8])
      expect(UpstreamMirror::MediaCache.new(mirror.reload).local_path(:preview)).to eq(preview)
    end
  end

  it "replaces a truncated cache entry with the exact upstream original" do
    original = File.binread(Rails.root.join("spec/fixtures/files/apng_inspector/static_png.png"))
    checksum = Digest::MD5.hexdigest(original)
    url = "https://static1.e926.net/data/#{checksum[0, 2]}/#{checksum[2, 2]}/#{checksum}.png"
    mirror = UpstreamMirrorPost.create!(upstream_id: 779, upstream_state: "available", md5: checksum, file_ext: "png",
                                       file_size: original.bytesize, original_url: url, cached_at: Time.current)
    Dir.mktmpdir do |root|
      folder = File.join(root, "public", checksum.first(2))
      FileUtils.mkdir_p(folder)
      path = File.join(folder, "#{checksum}-original.png")
      File.binwrite(path, original.byteslice(0, 8))
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      storage = UpstreamMirror::Storage.new(nil)
      allow(storage).to receive(:allocate).with(original.bytesize, kind: :original).and_yield(root, original.bytesize)
      response = instance_double(Net::HTTPOK)
      allow(response).to receive(:read_body).and_yield(original)
      client = instance_double(UpstreamMirror::Client)
      allow(UpstreamMirror::Client).to receive(:new).and_return(client)
      expect(client).to receive(:media).with(url, preview: false).and_yield(response)

      cache = UpstreamMirror::MediaCache.new(mirror, storage: storage)
      expect(cache.local_path(:original)).to be_nil
      expect(cache.cache_media!(:original, raise_errors: true)).to eq(path)
      expect(File.binread(path)).to eq(original)
    end
  end
end
