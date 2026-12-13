# frozen_string_literal: true

class UpstreamMirrorDashboardSnapshotJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 15.minutes.to_i

  CACHE_KEY = "upstream-mirror-dashboard-v1"

  def perform
    snapshot = ApplicationRecord.with_timeout(90.seconds.in_milliseconds) { collect }
    if snapshot
      Rails.cache.write(CACHE_KEY, snapshot, expires_in: 2.days)
    else
      Rails.logger.warn("Upstream mirror dashboard statistics did not finish; retaining the previous snapshot")
    end
  end

  private

  def collect
    posts = UpstreamMirrorPost.public_catalog
    indexed, saved, archived, imported_posts, reviewed, with_reasons = posts.pick(Arel.sql(<<~SQL.squish))
      count(*),
      count(*) FILTER (WHERE cached_at IS NOT NULL),
      count(*) FILTER (WHERE cached_at IS NOT NULL AND upstream_state IN ('deleted', 'unavailable')),
      count(*) FILTER (WHERE native_post_id IS NOT NULL),
      count(*) FILTER (WHERE upstream_state = 'deleted' AND upstream_data ? 'removal_review'),
      count(*) FILTER (WHERE upstream_state = 'deleted' AND upstream_data #> '{removal_review,reasons}' <> '[]'::jsonb)
    SQL
    tag_count, imported_tags = UpstreamMirrorTag.pick(Arel.sql("count(*), count(*) FILTER (WHERE native_projected = true)"))
    users, imported_users = User.where.not(upstream_id: nil).pick(Arel.sql("count(*) FILTER (WHERE upstream_name IS NOT NULL), count(*)"))
    streams = UpstreamCommunityEntry.group(:kind).pluck(:kind, Arel.sql("count(*)"), Arel.sql("count(*) FILTER (WHERE projected = true)"))
    {
      recorded_at: Time.current, indexed: indexed, saved: saved, archived: archived, tag_count: tag_count,
      counts: streams.to_h { |kind, count, _| [kind, count] }.merge("posts" => indexed, "tags" => tag_count,
        "users" => users, "post_removal_reasons" => reviewed),
      imported: streams.to_h { |kind, _, count| [kind, count] }.merge("posts" => imported_posts, "tags" => imported_tags,
        "users" => imported_users, "post_removal_reasons" => with_reasons),
      recent_errors: recent_errors(posts),
    }
  end

  def recent_errors(posts)
    posts.where("media_error IS NOT NULL OR preview_error IS NOT NULL OR media_check_error IS NOT NULL")
         .order(Arel.sql("GREATEST(media_retry_at, preview_retry_at, media_check_at) DESC NULLS LAST"), id: :desc)
         .limit(10).map do |post|
      {
        number: post.public_number, native_post_id: post.native_post_id, upstream_id: post.upstream_id,
        errors: {
          "原件缓存" => [post.media_error, post.media_retry_at],
          "缩略图" => [post.preview_error, post.preview_retry_at],
          "巡检与索引验证" => [post.media_check_error, post.media_check_at],
        },
      }
    end
  end
end
