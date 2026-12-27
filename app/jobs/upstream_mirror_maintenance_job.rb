# frozen_string_literal: true

class UpstreamMirrorMaintenanceJob
  include Sidekiq::Job
  sidekiq_options queue: :low_prio, retry: false, lock: :until_and_while_executing, lock_ttl: 15.minutes.to_i

  CACHE_KEY = "mirror-database-maintenance-v1"
  TABLES = %w[upstream_mirror_posts upstream_mirror_tags upstream_community_entries upstream_mirror_objects
              posts tags comments notes forum_posts users tag_aliases tag_implications].freeze

  def perform
    snapshot = { at: Time.current, result: "仅监测" }
    settings = UpstreamMirrorSetting.current
    ApplicationRecord.connection_pool.with_connection do |db|
      snapshot[:size] = db.select_value("SELECT pg_database_size(current_database())")
      snapshot[:tables] = stats(db)
      if settings.database_maintenance?
        snapshot[:result] = optimize(db, snapshot[:tables])
      end
    end
  rescue ActiveRecord::StatementInvalid, PG::Error => e
    snapshot[:result] = "维护暂缓（#{e.class.name.demodulize}），下轮重试。" if snapshot
    Rails.logger.warn("Mirror database maintenance deferred: #{e.class}")
  ensure
    Rails.cache.write(CACHE_KEY, snapshot, expires_in: 2.days) if snapshot
  end

  private

  def stats(db)
    db.select_all(<<~SQL).to_a
      SELECT relname, n_live_tup, n_dead_tup, n_mod_since_analyze, pg_total_relation_size(relid) AS bytes,
             greatest(last_analyze, last_autoanalyze) AS analyzed,
             greatest(last_vacuum, last_autovacuum) AS vacuumed
        FROM pg_stat_user_tables
       WHERE schemaname = 'public' AND relname IN (#{TABLES.map { |name| db.quote(name) }.join(",")})
       ORDER BY bytes DESC
    SQL
  end

  def plan(rows)
    rows.filter_map do |row|
      live = row.fetch("n_live_tup")
      dead = row.fetch("n_dead_tup")
      changes = row.fetch("n_mod_since_analyze")
      vacuum = dead >= [20_000, live * 0.08].max && (!row["vacuumed"] || row["vacuumed"] < 6.hours.ago)
      analyze = changes >= [10_000, live * 0.03].max && (!row["analyzed"] || row["analyzed"] < 2.hours.ago)
      next unless vacuum || analyze
      [row.fetch("relname"), vacuum, vacuum ? dead : changes]
    end.max_by(&:last)
  end

  def optimize(db, rows)
    task = plan(rows)
    return "统计正常，无需额外维护" unless task
    return "数据库繁忙，本轮跳过" if db.select_value(<<~SQL)
      SELECT pg_is_in_recovery()
          OR EXISTS (SELECT 1 FROM pg_stat_progress_vacuum WHERE datname = current_database())
          OR EXISTS (SELECT 1 FROM pg_stat_progress_analyze WHERE datname = current_database())
          OR (SELECT count(*) FROM pg_stat_activity
               WHERE datname = current_database() AND state = 'active' AND pid <> pg_backend_pid()) >= 5
    SQL

    table, vacuum = task
    raise ArgumentError unless TABLES.include?(table)
    # VACUUM cannot be wrapped in a transaction. Restore session settings before
    # returning this connection to the application pool.
    table_bytes = rows.find { |row| row["relname"] == table }.fetch("bytes", 0)
    timeout = vacuum ? (120 + 90 * table_bytes.fdiv(1.gigabyte).ceil).clamp(120, 720) : 120
    limits = { "lock_timeout" => "500ms", "statement_timeout" => "#{timeout}s", "vacuum_cost_delay" => "5ms",
               "vacuum_cost_limit" => "200" }
    previous = limits.keys.index_with { |key| db.select_value("SHOW #{key}") }
    begin
      limits.each { |key, value| db.execute("SET #{key} = #{db.quote(value)}") }
      command = vacuum ? "VACUUM (ANALYZE, TRUNCATE FALSE, PARALLEL 0)" : "ANALYZE"
      db.execute("#{command} public.#{db.quote_table_name(table)}")
      "#{table} · #{vacuum ? '已回收可复用空间并更新统计' : '已更新统计'}"
    ensure
      previous.each { |key, value| db.execute("SET #{key} = #{db.quote(value)}") }
    end
  end
end
