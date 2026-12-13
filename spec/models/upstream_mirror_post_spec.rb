# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorPost do
  let(:md5) { "c934662baeda3a72a34bd9535a77552a" }
  let(:original) { "https://static1.e621.net/data/c9/34/#{md5}.png" }
  let(:preview) { "https://static1.e621.net/data/preview/c9/34/#{md5}.jpg" }
  let(:payload) do
    {
      "id" => 6_883_351, "description" => "Upstream description", "rating" => "s",
      "created_at" => "2024-01-02T03:04:05Z", "updated_at" => "2025-07-01T12:00:00Z",
      "uploader_id" => 42,
      "tags" => ["example_artist", "example_tag"],
      "files" => {
        "meta" => { "md5" => md5, "size" => 20 },
        "original" => { "url" => original }, "preview" => { "jpg" => preview }
      }
    }
  end

  it "indexes current API data and rewrites only the media host" do
    post = described_class.ingest([payload]).first

    expect(post).to have_attributes(
      original_url: original.sub("e621.net", "e926.net"),
      preview_url: preview.sub("e621.net", "e926.net"),
      description: "Upstream description", upstream_state: "available",
      tag_names: %w[example_artist example_tag], file_ext: "png", cached_at: nil
    )
    expect(described_class.public_catalog.search_saved("example_tag -other rating:s")).to contain_exactly(post)
    expect(post.upstream_data).to include(
      "created_at" => "2024-01-02T03:04:05Z", "updated_at" => "2025-07-01T12:00:00Z"
    )
  end

  it "preserves the media reference and metadata when a cached post is deleted" do
    post = described_class.ingest([payload]).first
    post.update!(cached_at: Time.current)
    deleted = { "id" => post.upstream_id, "flags" => { "deleted" => true } }

    described_class.ingest([deleted], observed_at: 1.second.from_now)

    expect(post.reload).to have_attributes(upstream_state: "deleted", md5: md5, description: "Upstream description")
    expect(described_class.archived).to contain_exactly(post)
  end

  it "keeps the upstream index and thumbnail when e621 withholds the original" do
    payload["files"]["original"]["url"] = nil
    post = described_class.ingest([payload]).first

    expect(post).to have_attributes(upstream_state: "available", original_url: nil,
                                    preview_url: preview.sub("e621.net", "e926.net"))
  end

  it "keeps the known file size when a refresh omits it for the same media" do
    post = described_class.ingest([payload]).first
    partial = payload.deep_dup
    partial["files"]["meta"].delete("size")
    described_class.ingest([partial], observed_at: 1.second.from_now)

    expect(post.reload.file_size).to eq(20)
  end

  it "keeps authenticated records out of public searches" do
    post = described_class.ingest([payload], account_scope: "account1").first

    expect(post).to be_restricted
    expect(described_class.public_catalog.search_saved("example_tag")).to be_empty
    expect(described_class.where(account_scope: "account2")).to be_empty
  end

  it "supports original grouped tags and file objects" do
    legacy = payload.except("files").merge(
      "file" => { "md5" => md5, "size" => 20, "url" => original },
      "preview" => { "url" => preview },
      "tags" => { "artist" => ["example_artist"], "general" => ["example_tag"] }
    )
    post = described_class.ingest([legacy]).first

    expect(post.artists).to eq(["example_artist"])
    expect(post.tag_names).to eq(%w[example_artist example_tag])
  end

  it "does not apply moderation or media from an older occupant of the same public number" do
    archived = described_class.ingest([payload.merge("flags" => { "pending" => true })]).first
    archived.update!(cached_at: Time.current)
    replacement = payload.deep_dup
    replacement["files"]["meta"]["md5"] = "b" * 32
    replacement["files"]["original"]["url"] = "https://static1.e621.net/data/bb/bb/#{'b' * 32}.png"
    replacement["flags"] = { "pending" => false }
    new_row = described_class.ingest([replacement], observed_at: 1.second.from_now).first

    described_class.ingest([payload.merge("flags" => { "deleted" => true })], observed_at: 2.seconds.from_now)
    expect(new_row.reload).to have_attributes(upstream_state: "available", preview_url: nil)
    expect(new_row.upstream_data.dig("moderation", "pending")).to eq(false)
    expect(archived.reload).to have_attributes(md5: md5, archive_key: "archive", cached_at: be_present)
  end
end
