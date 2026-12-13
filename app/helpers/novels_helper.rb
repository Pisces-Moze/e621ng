# frozen_string_literal: true

module NovelsHelper
  # 带文件修改时间的样式表链接，避免浏览器缓存旧版 novels.css
  def novel_stylesheet_tag
    path = Rails.root.join("public/novels.css")
    version = File.mtime(path).to_i
    tag.link(rel: "stylesheet", href: "/novels.css?v=#{version}", media: "screen")
  rescue StandardError
    tag.link(rel: "stylesheet", href: "/novels.css", media: "screen")
  end

  def novel_cover_script_tag
    version = File.mtime(Rails.root.join("public/novels-editor.js")).to_i
    javascript_include_tag "/novels-editor.js?v=#{version}", defer: true, nonce: content_security_policy_nonce
  end

  # 分类 → 颜色的唯一映射在 CSS 的 .nv-tagcat--* 里；这里只负责拼类名。
  def novel_tag_category_class(category)
    key = category.to_s
    key = "meta" unless Novel::TAG_CATEGORIES.key?(key)
    "nv-tagcat--#{key}"
  end
end
