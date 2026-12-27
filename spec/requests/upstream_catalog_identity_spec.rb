# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Upstream catalog identity" do
  include_context "as member"

  it "revalidates a cached preview only after checking the site's login" do
    member = CurrentUser.user
    sign_in_as member
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(true)
    video = create(:post, rating: "s")
    UpstreamMirrorPost.create!(upstream_id: 8_765_434, native_post: video, md5: video.md5, upstream_state: "available",
                               upstream_data: { "hide_from_anonymous" => true })

    Tempfile.create(["preview", ".jpg"]) do |file|
      file.write("cached thumbnail")
      file.flush
      cache = instance_double(UpstreamMirror::MediaCache, cached_asset: file.path, type: "image/jpeg")
      allow(UpstreamMirror::MediaCache).to receive(:new).and_return(cache)
      path = upstream_mirror_media_path(video.id, "preview")
      get path
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("private", "max-age=0", "must-revalidate")
      validator = response.headers.fetch("Last-Modified")
      get path, headers: { "If-Modified-Since" => validator }
      expect(response).to have_http_status(:not_modified)

      sign_in_as User.anonymous
      get path, headers: { "If-Modified-Since" => validator }
      expect(response).to have_http_status(:not_found)
    end
  end

  it "plays a mirrored video from its original source without a local encoding notice" do
    sign_in_as CurrentUser.user
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(false)
    video = create(:post, rating: "s")
    local_video = create(:post, rating: "s")
    [video, local_video].each { |post| post.update_columns(file_ext: "mp4") }
    mirror = UpstreamMirrorPost.create!(upstream_id: 8_765_433, native_post: video, md5: video.md5,
                                      upstream_state: "available", file_ext: "mp4", checked_at: Time.current,
                                      original_url: "https://static1.e926.net/data/#{video.md5[0, 2]}/#{video.md5[2, 2]}/#{video.md5}.mp4")

    get post_path(mirror.upstream_id)
    expect(response).to have_http_status(:ok)
    source = Nokogiri::HTML(response.body).at_css("video#image source")
    expect(source["type"]).to eq("video/mp4")
    expect(source["src"]).to include(upstream_mirror_media_path(video.id, "original"))
    expect(response.body).not_to include("视频的兼容版本正在生成")

    get catalog_post_path(local_video)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("视频的兼容版本正在生成")
  end

  it "keeps sample URLs separate from original media" do
    member = CurrentUser.user
    member.update!(default_image_size: "large")
    sign_in_as member
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(true)
    image = create(:post, rating: "s")
    image.update_columns(image_width: 3200, image_height: 2400)
    path = "#{image.md5[0, 2]}/#{image.md5[2, 2]}/#{image.md5}.jpg"
    sample = "https://static1.e926.net/data/sample/#{path}"
    mirror = UpstreamMirrorPost.ingest([{ "id" => 8_765_435, "rating" => "s",
                                          "file" => { "md5" => image.md5, "url" => sample, "ext" => "jpg",
                                                      "width" => 3200, "height" => 2400 } }]).first
    expect(mirror.original_url).to be_nil
    mirror.update!(native_post: image, original_url: sample, comments_checked_at: Time.current)

    original = upstream_mirror_media_path(image.id, "original")
    get post_path(mirror.upstream_id)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    sample_path = upstream_mirror_media_path(image.id, "sample")
    expect(page.at_css("img#image")["src"]).to eq(sample_path)
    expect(page.at_css('#image-resize-selector option[value="large"][selected]')).to be_present
    expect(image.reload.sample_url).to eq(sample_path)

    member.update!(default_image_size: "original")
    get post_path(mirror.upstream_id)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("img#image")["src"]).to eq(original)
    expect(page.at_css('#image-resize-selector option[value="original"][selected]')).to be_present

    get original
    expect(response).to have_http_status(:not_found)
    mirror.reload.update!(original_url: "https://static1.e926.net/data/#{path}")
    expect(UpstreamMirror::MediaCache.new(mirror).source(:original)).to eq(mirror.original_url)
    get original
    expect(response).to redirect_to(mirror.original_url)
  end

  it "streams private object ranges without exposing the bucket URL" do
    sign_in_as CurrentUser.user
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(true)
    image = create(:post, rating: "s")
    UpstreamMirrorPost.create!(upstream_id: 8_765_437, native_post: image, md5: image.md5, rating: "s",
                               file_ext: "mp4", file_size: 10, upstream_state: "deleted", cached_at: Time.current)
    store = instance_double(UpstreamMirror::ObjectStore)
    asset = UpstreamMirror::ObjectStore::Asset.new(store, "public/aa/#{image.md5}-original.mp4", 10, "rev")
    allow(UpstreamMirror::Storage).to receive(:new).and_return(instance_double(UpstreamMirror::Storage, find: asset))
    expect(store).to receive(:read).with(asset, range: 2..4).and_yield("abc")
    get upstream_mirror_media_path(image.id, "original"), headers: { "Range" => "bytes=2-4" }
    expect(response).to have_http_status(:partial_content)
    expect(response.headers["Content-Range"]).to eq("bytes 2-4/10")
    expect(response.body).to eq("abc")
    get upstream_mirror_media_path(image.id, "original"), headers: { "Range" => "bytes=42-" }
    expect(response.status).to eq(416)
  end

  it "serves 850px samples before uploading and checks identity before persisting both encodings" do
    sign_in_as CurrentUser.user
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(true)
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    image = create(:post, rating: "s")
    Dir.mktmpdir do |root|
      fixture = File.join(root, "source.png")
      ExternalCommand.run(Danbooru.config.vips_path, "black", fixture, "1700", "1200", timeout: 10)
      md5 = Digest::MD5.file(fixture).hexdigest
      image.update_columns(md5: md5, file_ext: "png", image_width: 1700, image_height: 1200)
      mirror = UpstreamMirrorPost.create!(upstream_id: 8_765_431, native_post: image, md5: md5, file_ext: "png",
                                         file_size: File.size(fixture), upstream_state: "available")
      folder = File.join(root, "public", md5.first(2))
      FileUtils.mkdir_p(folder)
      File.rename(fixture, File.join(folder, "#{md5}-original.png"))
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      storage = UpstreamMirror::Storage.new(nil)
      allow(storage).to receive(:object_store).and_return(double(find: nil))
      allow(UpstreamMirror::Storage).to receive(:new).and_return(storage)
      expect(UpstreamMirrorSampleJob).to receive(:perform_async).once.with(mirror.id, mirror.media_identity)
      get upstream_mirror_media_path(image.id, "sample_webp")
      expect(response.media_type).to eq("image/webp")
      expect(response.body.b.byteslice(8, 4)).to eq("WEBP")
      get upstream_mirror_media_path(image.id, "sample")
      expect(response.media_type).to eq("image/jpeg")
      expect(response.body.b).to start_with("\xFF\xD8".b)
      UpstreamMirrorSampleJob.new.perform(mirror.id, [])
      expect(Dir.children(folder).size).to eq(1)
      expect(storage).to receive(:allocate).twice.and_yield(root, 100_000)
      UpstreamMirrorSampleJob.new.perform(mirror.id, mirror.media_identity)
      expect(Dir.children(folder).size).to eq(3)
    end
  end

  it "creates and reuses 850px samples while serving the original separately" do
    sign_in_as CurrentUser.user
    allow(UpstreamMirror::Client).to receive(:enabled?).and_return(true)
    image = create(:post, rating: "s")

    Dir.mktmpdir do |root|
      fixture = File.join(root, "source.png")
      _, _, status = ExternalCommand.run(Danbooru.config.vips_path, "black", fixture, "1700", "1200", timeout: 10)
      expect(status.success?).to be(true)
      original = File.binread(fixture)
      md5 = Digest::MD5.hexdigest(original)
      image.update_columns(md5: md5, file_ext: "png", image_width: 1700, image_height: 1200)
      UpstreamMirrorPost.create!(upstream_id: 8_765_436, native_post: image, md5: md5, file_ext: "png",
                                 file_size: original.bytesize, upstream_state: "deleted", cached_at: Time.current)
      folder = File.join(root, "public", md5.first(2))
      FileUtils.mkdir_p(folder)
      File.rename(fixture, File.join(folder, "#{md5}-original.png"))
      allow(UpstreamMirror::Storage).to receive(:default_path).and_return(root)
      storage = UpstreamMirror::Storage.new(nil)
      allow(UpstreamMirror::Storage).to receive(:new).and_return(storage)
      expect(storage).to receive(:allocate).twice.and_yield(root, 100_000)

      sample_url = upstream_mirror_media_path(image.id, "sample")
      get sample_url
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("image/jpeg")
      expect(ImageSampler.oriented_dimensions(File.join(folder, "#{md5}-sample.jpg"))).to eq([1204, 850])

      get upstream_mirror_media_path(image.id, "sample_webp")
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("image/webp")
      get upstream_mirror_media_path(image.id, "original")
      expect(response.body.b).to eq(original)

      sign_in_as User.anonymous
      get sample_url
      expect(response).to have_http_status(:ok)
    end
  end

  it "serves the public upstream ID, keeps a reused ID's cached archive separate, and displays imported comments" do
    sign_in_as CurrentUser.user
    archived_post = create(:post, rating: "s")
    active_post = create(:post, rating: "s")
    remote_id = 8_765_431
    old = UpstreamMirrorPost.create!(upstream_id: remote_id, native_post: archived_post, md5: archived_post.md5,
                                     upstream_state: "deleted", cached_at: Time.current, checked_at: 1.minute.ago,
                                     upstream_data: { "created_at" => "2024-01-01T00:00:00Z",
                                                      "removal_review" => { "reasons" => [{ "reason" => "Archived reason", "created_at" => "2024-04-01T00:00:00Z" }] } })
    expect(old.public_number).to eq("#{remote_id}-archive")
    replacement = UpstreamMirrorPost.ingest([{ "id" => remote_id, "rating" => "s",
                                                "created_at" => "2025-01-01T00:00:00Z",
                                                "file" => { "md5" => active_post.md5 } }]).first
    replacement.update!(native_post: active_post, comments_checked_at: Time.current)
    UpstreamCommunityEntry.ingest("comments", [
      { "id" => 501, "post_id" => remote_id, "creator_id" => 502, "created_at" => "2025-02-01T00:00:00Z",
        "body" => "Locally projected comment" },
      { "id" => 503, "post_id" => remote_id, "creator_id" => 502, "created_at" => "2024-02-01T00:00:00Z",
        "body" => "Original archived comment" },
      { "id" => 504, "post_id" => remote_id, "creator_id" => 502, "body" => "Ambiguous comment" },
    ])
    UpstreamMirror::CommunityCatalog.project("comments")

    get post_path(remote_id)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Locally projected comment")
    expect(response.body).not_to include("Original archived comment", "Ambiguous comment", "Archived reason")
    get post_path("#{remote_id}-archive")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(archived_post.md5, "上游已删除此作品", "Archived reason")
    expect(response.body).not_to include("Locally projected comment")
    expect(Comment.find_by!(upstream_id: 503).post_id).to eq(archived_post.id)
    expect(Comment.find_by(upstream_id: 504)).to be_nil

    get post_path("internal-#{archived_post.id}")
    expect(response).to redirect_to(post_path("#{remote_id}-archive"))

    get post_path(remote_id, format: :json)
    expect(response.parsed_body.fetch("id")).to eq(remote_id)
    get post_path("#{remote_id}-archive", format: :json)
    expect(response.parsed_body.fetch("id")).to eq("#{remote_id}-archive")
  end

  it "counts each locally projected work only once" do
    post = create(:post, rating: "s")
    mirror = UpstreamMirrorPost.create!(upstream_id: 8_765_432, native_post: post,
                                        upstream_state: "available", tag_names: %w[example_local_tag])
    UpstreamMirror::NativeCatalog.count_existing_tags
    UpstreamMirror::NativeCatalog.count_existing_tags

    expect(Tag.find_by!(name: "example_local_tag").display_post_count).to eq(1)
    expect(mirror.reload.native_counted_tags).to eq(%w[example_local_tag])
  end
end
