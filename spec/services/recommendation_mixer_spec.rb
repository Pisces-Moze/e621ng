# frozen_string_literal: true

require "rails_helper"

RSpec.describe RecommendationMixer do
  def work(id, tags, parent: nil)
    Post.new(id: id, md5: id.to_s.rjust(32, "0"), parent_id: parent, tag_string: tags)
  end

  it "bounds the strongest tag and avoids served, related and recently viewed posts" do
    pool = (1..160).map { |id| work(id, id <= 80 ? "dominant artist1" : "other") }
    pool << work(200, "other", parent: 7)
    scores = pool.to_h { |p| [p.id, p.id <= 80 ? 100.0 : 1.0] }
    served = [7]
    3.times do
      mixer = described_class.new(viewed: { 5 => Time.current }, served: served, dominant: "dominant",
                                  artists: Set["artist1"], refresh: true)
      page = mixer.mix(pool, scores).first(40)
      expect(page.size).to eq(40)
      expect(page.count { |post| post.tag_array.include?("dominant") }).to eq(16)
      expect(page.map(&:id) & (served + [200, 5])).to be_empty
      served.concat(page.map(&:id))
    end
  end

  it "demotes repeated creators and keeps a narrow pool usable" do
    posts = [work(1, "a"), work(2, "a"), work(3, "b")]
    mixer = described_class.new(viewed: {}, served: [], dominant: "a", artists: Set["a", "b"], refresh: false)
    expect(mixer.mix(posts, { 1 => 10, 2 => 9, 3 => 8 }).map(&:id)).to eq([1, 3, 2])
  end
end
