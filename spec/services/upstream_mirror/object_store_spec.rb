# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirror::ObjectStore do
  let(:settings) { UpstreamMirrorSetting.current }
  let(:options) do
    { "endpoint" => "https://s3.us-east-1.amazonaws.com", "bucket" => "mirror-only", "region" => "us-east-1",
      "access_key" => "example", "secret_key" => "private-example", "quota_gib" => "10", "enabled" => "1" }
  end
  let(:key) { "public/aa/#{"a" * 32}-original.png" }
  let(:s3) { Aws::S3::Client.new(stub_responses: true) }
  let(:cos) do
    options.merge("endpoint" => "https://cos.ap-guangzhou.myqcloud.com", "bucket" => "p621-1251234567", "region" => "auto")
  end

  before do
    described_class::HOT.clear
    Rails.cache.delete(described_class::FAILURE_KEY)
    client = s3
    allow(Aws::S3::Client).to receive(:new).and_return(client)
  end

  it "rejects untrusted endpoints without sending credentials" do
    expect { settings.configure_objects!(options.merge("endpoint" => "https://127.0.0.1")) }.to raise_error(ArgumentError)
    expect(s3.api_requests).to be_empty
  end

  it "protects the credentials and validates the SDK client options" do
    allow(SecureRandom).to receive(:hex).and_call_original
    allow(SecureRandom).to receive(:hex).with(16).and_return("abcdef0123456789")
    s3.stub_responses(:put_object, etag: "revision")
    s3.stub_responses(:head_object, content_length: 16, etag: "revision")
    s3.stub_responses(:get_object, body: "abcdef01")
    settings.configure_objects!(options.merge("access_key" => " example ", "secret_key" => " private-example "))
    expect(s3.api_requests.map { |r| r[:operation_name] }).to eq(%i[put_object head_object get_object])
    expect(s3.api_requests.last[:params]).to include(if_match: "revision", range: "bytes=0-7")
    expect(settings.reload.object_store.to_s).not_to include("private-example")
    expect(settings.object_credentials).to eq(%w[example private-example])
    allow(Aws::S3::Client).to receive(:new).and_call_original
    config = described_class.new(settings).send(:client).config
    expect(config.endpoint.host).to eq("s3.us-east-1.amazonaws.com")
    expect(config.force_path_style).to be(true)
  end

  it "signs Tencent COS requests with exactly one bucket prefix and the endpoint region" do
    allow(Aws::S3::Client).to receive(:new).and_call_original
    allow(settings).to receive(:object_credentials).and_return(%w[example private-example])
    host = "p621-1251234567.cos.ap-guangzhou.myqcloud.com"
    [cos["endpoint"], "https://#{host}/"].each do |endpoint|
      settings.object_store = described_class.configuration(cos.merge("endpoint" => endpoint), {})
      client = described_class.new(settings).send(:client)
      capture = Class.new(Seahorse::Client::Handler) do
        def call(context)
          throw :signed_request, context.http_request
        end
      end
      client.handlers.add(capture, step: :send)
      params = { bucket: cos["bucket"], key: "e621-mirror/v1/connection-check" }
      [[:put_object, { body: "check" }], [:head_object, {}], [:get_object, { range: "bytes=0-7" }]].each do |operation, extra|
        request = catch(:signed_request) { client.public_send(operation, **params, **extra) }
        expect(request.endpoint.to_s).to eq("https://#{host}/e621-mirror/v1/connection-check")
        expect(request.headers["authorization"]).to include("/ap-guangzhou/s3/aws4_request")
      end
    end
  end

  it "rejects an incomplete bucket, conflicting host or wrong region before making a request" do
    [{ "bucket" => "p621" }, { "endpoint" => "https://other-123.cos.ap-guangzhou.myqcloud.com" },
     { "region" => "ap-shanghai" }].each do |invalid|
      expect { settings.configure_objects!(cos.merge(invalid)) }.to raise_error(ArgumentError, /COS/)
    end
    expect(s3.api_requests).to be_empty
  end

  it "reports the failing signature stage without saving the candidate" do
    s3.stub_responses(:put_object, etag: "revision")
    s3.stub_responses(:head_object, "SignatureDoesNotMatch")
    expect { settings.configure_objects!(cos) }.to raise_error(UpstreamMirror::Client::Unavailable, /校验签名不匹配.*ap-guangzhou/)
    expect(settings.reload.object_store).to be_empty
  end

  it "writes under disk pressure, verifies ETag and size, and preserves remote reads after pausing writes" do
    Dir.mktmpdir do |root|
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      settings.update!(object_store: options.slice("bucket", "endpoint", "region").merge("enabled" => true, "quota_gib" => 10),
                       cache_mounts: [{ "enabled" => true, "reserve_gib" => 8, "path" => root }])
      storage = UpstreamMirror::Storage.new(settings)
      allow(storage).to receive(:space).and_return(total: 100.gigabytes, available: 6.gigabytes)
      allow(settings).to receive(:object_credentials).and_return(%w[example private])
      s3.stub_responses(:put_object, etag: "rev1")
      s3.stub_responses(:head_object, content_length: 4, etag: "rev1")
      s3.stub_responses(:get_object, body: "data")
      2.times { storage.write(key, 4, kind: :original) { |file| file.write("data") } }
      expect(settings.reload.object_usage).to eq("originals" => 4)
      expect(Dir.children(File.join(root, ".staging"))).to be_empty
      expect(storage.find(key, 10)).to be_nil
      expect(storage.candidates(11.gigabytes)).to be_empty
      settings.update!(object_store: settings.object_store.merge("enabled" => false))
      storage = UpstreamMirror::Storage.new(settings)
      expect(storage.candidates).to be_empty
      asset = storage.find(key, 4)
      expect(asset.key).to eq(key)
      data = +""
      storage.object_store.read(asset, range: 1..2) { |chunk| data << chunk }
      expect(data).to eq("at")
      expect(s3.api_requests.last[:operation_name]).to eq(:head_object)
      described_class::HOT.clear
      storage.with_file(asset) { |path| expect(File.binread(path)).to eq("data") }
      expect(s3.api_requests.last[:params]).to include(if_match: "rev1", key: "e621-mirror/v1/#{key}")
      expect { storage.with_file(asset) { |path| expect(File.binread(path)).to eq("data") } }.not_to change { s3.api_requests.size }
      expect(Dir.children(File.join(root, ".staging"))).to be_empty
    end
  end

  it "retains the original on readback mismatch and only offloads after a verified readback" do
    Dir.mktmpdir do |root|
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      settings.update!(object_store: { "rebalance" => true, "enabled" => true, "quota_gib" => 10, "bucket" => "example" },
                       cache_mounts: [{ "enabled" => true, "reserve_gib" => 8, "path" => root }])
      allow_any_instance_of(described_class).to receive(:client).and_return(s3)
      allow_any_instance_of(UpstreamMirror::Storage).to receive(:space).and_return(total: 100.gigabytes, available: 6.gigabytes)
      md5 = Digest::MD5.hexdigest("data")
      post = UpstreamMirrorPost.create!(upstream_id: 771, upstream_state: "available", md5: md5,
                                        file_ext: "png", file_size: 4, cached_at: 8.days.ago)
      path = File.join(root, "public", md5.first(2), "#{md5}-original.png")
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, "data")
      s3.stub_responses(:put_object, etag: "rev1")
      s3.stub_responses(:head_object, content_length: 4, etag: "rev1")
      s3.stub_responses(:get_object, body: "xxxx")
      expect(UpstreamMirror::Storage.new(settings).offload(path, post)).to be_nil
      expect(File.binread(path)).to eq("data")
      s3.stub_responses(:get_object, body: "data")
      Rails.cache.delete("#{UpstreamMirrorRebalanceJob::CACHE_KEY}-cursor")
      UpstreamMirrorRebalanceJob.new.perform
      expect(File.exist?(path)).to be(false)
      expect(UpstreamMirror::MediaCache.new(post).cached_asset(:original).bytes).to eq(4)
    end
  end

  it "keeps a failed upload out of the index and falls back to disk without downloading twice" do
    Dir.mktmpdir do |root|
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      settings.update!(object_store: { "enabled" => true, "quota_gib" => 10, "bucket" => "example" })
      allow(settings).to receive(:object_credentials).and_return(%w[example private])
      storage = UpstreamMirror::Storage.new(settings)
      allow(storage.object_store).to receive(:client).and_return(s3)
      allow(storage).to receive(:space).and_return(total: 100.gigabytes, available: 6.gigabytes)
      allow(storage).to receive(:rand).and_return(0.99, 0.01)
      s3.stub_responses(:put_object, etag: "rev1")
      s3.stub_responses(:head_object, content_length: 3, etag: "rev1")
      calls = 0
      storage.write(key, 4, kind: :original) { |file| calls += 1; file.write("data") }
      expect(calls).to eq(1)
      expect(s3.api_requests.last[:operation_name]).to eq(:head_object)
      expect(UpstreamMirrorObject.count).to eq(0)
      expect(File.binread(storage.find(key))).to eq("data")
    end
  end
end
