# frozen_string_literal: true

class NovelEngagement < ApplicationRecord
  belongs_to :novel
  belongs_to :user

  def self.read!(novel, user, token, chapter_id:)
    now = Time.current
    recommended = recommended?(novel, user, token)
    saved = upsert_all([{ novel_id: novel.id, user_id: user.id, read_at: now, recommended_at: (now if recommended),
                  chapters_read: [chapter_id] }],
               unique_by: %i[novel_id user_id], on_duplicate: Arel.sql(<<~SQL.squish))
      read_at = GREATEST(novel_engagements.read_at, EXCLUDED.read_at),
      recommended_at = CASE
        WHEN EXCLUDED.recommended_at IS NOT NULL AND
             (novel_engagements.recommended_at IS NULL OR novel_engagements.recommended_at < EXCLUDED.recommended_at - interval '14 days')
        THEN EXCLUDED.recommended_at ELSE novel_engagements.recommended_at END,
      chapters_read = array_remove(novel_engagements.chapters_read, EXCLUDED.chapters_read[1]) || EXCLUDED.chapters_read
      WHERE novel_engagements.read_at IS NULL
         OR novel_engagements.read_at < EXCLUDED.read_at - interval '1 hour'
         OR (EXCLUDED.recommended_at IS NOT NULL AND
             (novel_engagements.recommended_at IS NULL OR novel_engagements.recommended_at < EXCLUDED.recommended_at - interval '14 days'))
         OR novel_engagements.chapters_read[cardinality(novel_engagements.chapters_read)] IS DISTINCT FROM EXCLUDED.chapters_read[1]
    SQL
    NovelRecommendations.invalidate_profile(user.id) if saved.rows.any?
  end

  def self.token(novel, user, batch: nil)
    verifier.generate([novel.id, user.id, batch].compact, purpose: :novels, expires_in: 1.day)
  end

  def self.recommended?(novel, user, token)
    recommendation_payload(novel, user, token).present?
  end

  def self.recommendation_payload(novel, user, token)
    return unless token.is_a?(String) && token.bytesize < 512

    payload = verifier.verified(token, purpose: :novels)
    payload if payload.is_a?(Array) && payload.first(2) == [novel.id, user.id]
  end

  def self.verifier
    Rails.application.message_verifier("novel_recommendations")
  end

  # 最近 N 天的阅读 / 收藏 / 评分 / 评论按天汇总，供作者端图表使用
  def self.daily_series(novel_ids, days: 14)
    start = (days - 1).days.ago.beginning_of_day
    dates = (0...days).map { |i| (start + i.days).to_date }
    series = {
      "阅读" => dates.index_with(0),
      "收藏" => dates.index_with(0),
      "评分" => dates.index_with(0),
      "评论" => dates.index_with(0),
    }
    return { dates: dates, series: series } if novel_ids.empty?

    where(novel_id: novel_ids)
      .where("read_at >= :s OR favorited_at >= :s OR rated_at >= :s", s: start)
      .pluck(:read_at, :favorited_at, :rated_at)
      .each do |read_at, favorited_at, rated_at|
        series["阅读"][read_at.to_date] += 1 if read_at && read_at >= start
        series["收藏"][favorited_at.to_date] += 1 if favorited_at && favorited_at >= start
        series["评分"][rated_at.to_date] += 1 if rated_at && rated_at >= start
      end

    NovelComment.where(novel_id: novel_ids).where("created_at >= ?", start).pluck(:created_at).each do |created_at|
      series["评论"][created_at.to_date] += 1
    end

    { dates: dates, series: series }
  end

  def self.stats(ids)
    where(novel_id: ids).group(:novel_id).pluck(:novel_id, Arel.sql("count(read_at), count(rating), avg(rating)"))
                        .to_h { |id, reads, ratings, average| [id, [reads, ratings, average&.round(1)]] }
  end

  def self.recommendation_stats(ids)
    where(novel_id: ids).group(:novel_id)
                        .pluck(:novel_id, Arel.sql("COUNT(read_at), COUNT(rating), AVG(rating), COUNT(favorited_at)"))
                        .to_h { |id, *stats| [id, stats] }
  end
end
