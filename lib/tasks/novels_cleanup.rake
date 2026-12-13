# frozen_string_literal: true

namespace :novels do
  desc "删除 24 小时前创建且没有任何内容的草稿。DRY_RUN=1 只打印将删除的 id/title"
  task cleanup_empty_drafts: :environment do
    dry_run = ENV["DRY_RUN"] == "1"
    cutoff = 24.hours.ago
    scope = Novel.where(review_status: "draft").where("updated_at < ?", cutoff)
    deleted = 0

    scope.find_each do |novel|
      next unless empty_draft?(novel)

      title = novel.title
      if dry_run
        puts "[DRY_RUN] would delete id=#{novel.id} title=#{title.inspect}"
      else
        puts "[DELETE] id=#{novel.id} title=#{title.inspect}"
        novel.destroy!
        deleted += 1
      end
    end

    puts "cleanup_empty_drafts: candidates=#{scope.count} deleted=#{deleted} dry_run=#{dry_run}"
  end
end

def empty_draft?(novel)
  draft = novel.draft || {}
  return false if novel.draft_cover_id.present?
  return false if draft["title"].present? || draft["synopsis"].present? || draft["body"].present?
  return false if draft["content_rating"].present?
  return false if novel.draft_tag_groups.any?

  chapters = NovelManuscript.from(draft)
  chapters.all? { |chapter| NovelManuscript.text(chapter).blank? }
rescue NovelManuscript::Invalid
  false
end
