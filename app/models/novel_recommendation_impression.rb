# frozen_string_literal: true

class NovelRecommendationImpression < ApplicationRecord
  belongs_to :novel
  belongs_to :user

  def self.record_batch!(user, batch, books)
    now = Time.current
    rows = books.each_with_index.map do |book, position|
      { novel_id: book.id, user_id: user.id, batch: batch, position: position, created_at: now }
    end
    insert_all(rows, unique_by: :index_novel_impressions_on_batch_position) if rows.any?
  end

  def self.click!(user, batch, novel)
    where(user: user, batch: batch, novel: novel, clicked_at: nil).update_all(clicked_at: Time.current) if batch
  end

  def self.recent_totals
    where(created_at: 7.days.ago..).pick(Arel.sql("COUNT(*), COUNT(clicked_at)"))
  end
end
