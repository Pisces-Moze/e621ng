# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorSampleBackfillJob do
  let(:settings) { UpstreamMirrorSetting.current }
  let(:s3) { Aws::S3::Client.new(stub_responses: true) }
  let(:source) { File.join(@root, "test.png") }
  let(:md5) { Digest::MD5.file(source).hexdigest }
  let(:base) { "public/#{md5.first(2)}/#{md5}" }
  let(:mirror) do
    url = "https://static1.e926.net/data/#{md5[0, 2]}/#{md5[2, 2]}/#{md5}.png"
    UpstreamMirrorPost.create!(upstream_id: 4242, md5: md5, file_size: File.size(source), file_ext: "png",
                               upstream_state: "available", original_url: url)
  end

  around do |example|
    Dir.mktmpdir do |root|
      @root = root
      example.run
    end
  end

  before do
    ExternalCommand.run(Danbooru.config.vips_path, "black", source, "1700", "1200", timeout: 10)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(UpstreamMirror::Storage).to receive(:default_path).and_return(@root)
    settings.update!(object_store: { "enabled" => true, "quota_gib" => 10, "bucket" => "example" },
                     cache_mounts: [{ "enabled" => true, "reserve_gib" => 8, "path" => @root }])
    allow_any_instance_of(UpstreamMirror::Storage).to receive(:space).and_return(total: 100.gigabytes, available: 6.gigabytes)
    allow_any_instance_of(UpstreamMirror::ObjectStore).to receive(:client).and_return(s3)
    sizes = {}
    s3.stub_responses(:put_object, lambda { |ctx|
      sizes[ctx.params[:key]] = ctx.params[:body].size
      { etag: "test" }
    })
    s3.stub_responses(:head_object, lambda { |ctx|
      { content_length: sizes.fetch(ctx.params[:key]), etag: "test" }
    })
    client = instance_double(UpstreamMirror::Client)
    response = instance_double(Net::HTTPOK)
    allow(response).to receive(:read_body).and_yield(File.binread(source))
    allow(UpstreamMirror::Client).to receive(:new).and_return(client)
    allow(client).to receive(:media).and_yield(response)
  end

  it "writes both encodings without downloading the COS original and warms the web cache" do
    cache = UpstreamMirror::MediaCache.new(mirror)
    expect(cache.cache_media!(:original, raise_errors: true)).to be_present
    expect(mirror.reload.cached_at).to be_present
    expect(UpstreamMirrorObject.pluck(:object_key)).to match_array(%W[#{base}-original.png #{base}-sample.jpg #{base}-sample_webp.webp])
    expect(settings.reload.object_usage["samples"]).to be_positive
    UpstreamMirror::ObjectStore::HOT.clear
    storage = UpstreamMirror::Storage.new(settings)
    %i[sample sample_webp].each do |kind|
      storage.with_file(cache.fetch_sample!(kind)) { |path| expect(ImageSampler.oriented_dimensions(path)).to eq([1204, 850]) }
    end
    expect(cache.prepare_samples!).to be_nil
    expect(s3.api_requests.map { |r| r[:operation_name] }).to eq(%i[put_object head_object] * 3)
  end

  it "resumes with the missing encoding and only retries the matching identity" do
    cache = UpstreamMirror::MediaCache.new(mirror)
    identity = mirror.media_identity
    storage = UpstreamMirror::Storage.new(settings)
    allow(storage).to receive(:upload_sample!).and_call_original
    allow(storage).to receive(:upload_sample!).with("#{base}-sample_webp.webp", anything).and_raise(UpstreamMirror::Client::Unavailable)
    expect(UpstreamMirrorSampleJob).to receive(:perform_in).with(3.minutes, mirror.id, identity, true)
    UpstreamMirror::MediaCache.new(mirror, storage: storage).cache_media!(:original, raise_errors: true)
    expect(mirror.reload).to have_attributes(media_error: nil, media_attempts: 0, cached_at: be_present)
    expect(cache.cached_asset(:sample)).to be_present
    expect(cache.cached_asset(:sample_webp)).to be_nil
    UpstreamMirrorSampleJob.new.perform(mirror.id, [], true)
    expect(cache.cached_asset(:sample_webp)).to be_nil
    UpstreamMirrorSampleJob.new.perform(mirror.id, identity, true)
    expect(cache.cached_asset(:sample_webp)).to be_present
    expect(s3.api_requests.count { |r| r[:operation_name] == :put_object }).to eq(3)
  end

  it "backfills disk originals, respecting pause, interval and the per-run budget" do
    mirror.update!(cached_at: 1.day.ago)
    path = File.join(@root, "#{base}-original.png")
    FileUtils.mkdir_p(File.dirname(path))
    FileUtils.cp(source, path)
    settings.update!(sync_controls: { "sample_backfill" => 0 })
    described_class.new.perform
    expect(s3.api_requests).to be_empty
    settings.update!(sync_controls: { "sample_backfill" => 1 })
    described_class.new.perform
    state = settings.reload.sync_progress.fetch("sample_backfill")
    expect(state).to include("checked" => 1, "uploaded" => 1)
    expect(File.file?(path)).to be(true)
    expect(settings.sync_due?("sample_backfill")).to be(false)
    expect(s3.api_requests.map { |r| r[:operation_name] }).to eq(%i[put_object head_object] * 2)
  end

  it "does not upscale or flatten animations" do
    cache = UpstreamMirror::MediaCache.new(mirror)
    allow(ApngInspector).to receive(:is_animated?).and_return(true, false)
    expect(cache.prepare_samples!(source)).to be_nil
    allow(ImageSampler).to receive(:oriented_dimensions).and_return([640, 480])
    expect(cache.prepare_samples!(source)).to be_nil
    expect(s3.api_requests).to be_empty
  end
end
