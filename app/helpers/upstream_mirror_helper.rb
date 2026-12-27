# frozen_string_literal: true

module UpstreamMirrorHelper
  def mirror_thumbnail(post, restricted: nil)
    cache = UpstreamMirror::MediaCache.new(post)
    return unless cache.cached_asset(:preview) || post.cached_at || (post.upstream_state == "available" && post.preview_url)

    staff_upstream_mirror_media_path(post.upstream_id, "preview")
  end

  def mirror_badges(post)
    status = post.upstream_display_status
    cloud = "M6 18h12a4 4 0 0 0 0-8h-1a6 6 0 0 0-11-1 4.5 4.5 0 0 0 0 9Z"
    label, symbol = case status
                    when :available then ["e621 有索引", "M9 13l2 2 4-4"]
                    when :media_missing then ["e621 有索引，e926 原件不可用", "M12 10v3m0 2h.01"]
                    when :deleted then ["上游已删除", "M10 11l4 4m0-4-4 4"]
                    else ["上游暂未找到，等待复查", "M9 13h6"]
                    end
    local = post.cached_at.present? && UpstreamMirror::MediaCache.new(post, storage: mirror_badge_storage).cached_asset(:original).present?
    badges = [
      mirror_badge("#{cloud} #{symbol}", label, status == :available),
      mirror_badge("M4 14h16v5H4z M4 14l3-8h10l3 8 M7 16.5h.01", local ? "本站已缓存原件" : "本站暂无原件", local),
    ]
    tag.span(safe_join(badges), class: "mirror-badges")
  end

  private

  def mirror_badge_storage
    @mirror_badge_storage ||= UpstreamMirror::Storage.new
  end

  def mirror_badge(path, label, active)
    icon = tag.svg(tag.path(d: path), viewBox: "0 0 24 24", width: 16, height: 16, fill: "none",
                   stroke: "currentColor", "stroke-width": 1.8, "stroke-linecap": "round",
                   "stroke-linejoin": "round", aria: { hidden: true })
    tag.span(icon, class: "mirror-badge", data: { active: active }, title: label, role: "img", aria: { label: label })
  end
end
