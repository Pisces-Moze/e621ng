# frozen_string_literal: true

require "rails_helper"

RSpec.describe UpstreamMirrorMaintenanceJob do
  let(:job) { described_class.new }

  it "selects at most one changed table and respects recent autovacuum" do
    first = { "relname" => "posts", "n_live_tup" => 1_000_000, "n_dead_tup" => 200_000, "n_mod_since_analyze" => 1 }
    second = first.merge("relname" => "tags", "n_dead_tup" => 0, "n_mod_since_analyze" => 50_000)
    expect(job.send(:plan, [first, second])).to eq(["posts", true, 200_000])
    expect(job.send(:plan, [first.merge("vacuumed" => Time.current), second])).to eq(["tags", false, 50_000])
    expect(job.send(:plan, [second.merge("analyzed" => Time.current)])).to be_nil
  end

  it "collects size and live database statistics without maintenance when disabled" do
    UpstreamMirrorSetting.current.update!(database_maintenance: false)
    expect(job).not_to receive(:optimize)
    expect(Rails.cache).to receive(:write).with(described_class::CACHE_KEY, hash_including(size: be_positive, result: "仅监测"), anything)
    job.perform
  end
end
