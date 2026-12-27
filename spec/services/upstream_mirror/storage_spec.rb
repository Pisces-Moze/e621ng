# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirror::Storage do
  it "renders separate disk segments and amounts for each kind of cache" do
    disks = [["/cache", { total: 100.kilobytes, available: 50.kilobytes },
              { originals: 30.kilobytes, thumbnails: 10.kilobytes, samples: 5.kilobytes }]]
    html = ApplicationController.renderer.render(partial: "staff/admin_dashboards/disks", locals: { disks: disks })
    expect(html).to include("原件缓存", "缩略图", "850px 样图", "--originals-end: 30.0%", "--thumbnails-end: 40.0%",
                            "--samples-end: 45.0%", "--used-end: 50.0%")
  end

  it "counts original files, thumbnails and sample files separately" do
    Dir.mktmpdir do |root|
      folder = File.join(root, "public", "aa")
      FileUtils.mkdir_p(folder)
      md5 = "a" * 32
      files = %w[original.png preview.jpg generated_preview.jpg sample.jpg sample_webp.webp]
      sizes = files.map do |name|
        path = File.join(folder, "#{md5}-#{name}")
        File.binwrite(path, "data")
        File.stat(path).blocks * 512
      end
      File.binwrite(File.join(folder, ".incoming-partial"), "data")

      expect(described_class.new(nil).cache_usage(root)).to eq(
        originals: sizes[0], thumbnails: sizes[1] + sizes[2], samples: sizes[3] + sizes[4]
      )
    end
  end

  it "skips disks below their reserve and still searches read-only disks" do
    Dir.mktmpdir do |root|
      primary = File.join(root, "primary")
      secondary = File.join(root, "secondary")
      archive = File.join(root, "archive")
      FileUtils.mkdir_p([primary, secondary, archive])
      allow(described_class).to receive(:default_path).and_return(secondary)
      settings = double(cache_mounts: [
        { "path" => secondary, "priority" => 20, "reserve_gib" => 1, "enabled" => true },
        { "path" => primary, "priority" => 10, "reserve_gib" => 1, "enabled" => true },
        { "path" => archive, "priority" => 1, "reserve_gib" => 0, "enabled" => false },
      ])
      storage = described_class.new(settings)
      allow(storage).to receive(:mounted?).and_return(true)
      allow(storage).to receive(:space).with(primary).and_return(available: 1.gigabyte + 500)
      allow(storage).to receive(:space).with(secondary).and_return(available: 1.gigabyte + 1500)

      allow(storage).to receive(:volumes).and_return(storage.mounts.each_with_index.to_h { |row, i| [i, [row]] })
      expect(storage.paths).to contain_exactly(archive, primary, secondary)
      expect(storage.allocate(1000) { |path, budget| [path, budget] }).to eq([secondary, 1000])
      expect { storage.allocate(1600) { raise "unexpected allocation" } }.to raise_error(UpstreamMirror::Client::Unavailable)
    end
  end

  it "counts bind mounts once and applies the largest reserve regardless of legacy priority" do
    Dir.mktmpdir do |root|
      second = File.join(root, "other")
      FileUtils.mkdir_p(second)
      allow(described_class).to receive(:default_path).and_return(root)
      storage = described_class.new(double(cache_mounts: [
        { "path" => root, "priority" => 10, "reserve_gib" => 0, "enabled" => true },
        { "path" => second, "priority" => 500, "reserve_gib" => 8, "enabled" => true },
      ]))
      allow(storage).to receive(:mounted?).and_return(true)
      allow(storage).to receive(:space).and_return(total: 100.gigabytes, available: 9.gigabytes)
      expect(storage.candidates.size).to eq(1)
      expect(storage.candidates.first[:paths]).to contain_exactly(root, second)
      expect(storage.candidates(2.gigabytes)).to be_empty
      storage.allocate(700.megabytes) do
        expect { storage.allocate(700.megabytes) }.to raise_error(UpstreamMirror::Client::Unavailable)
      end
    end
  end
end
