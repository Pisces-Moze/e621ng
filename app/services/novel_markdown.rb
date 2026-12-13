# frozen_string_literal: true

# 小说内容的唯一 Markdown 入口。
#
# 规则：
# - 新章节存 `chapter["markdown"]`，旧章节存 `chapter["html"]`；
# - 新简介存 `synopsis` + `synopsis_format="markdown"`，旧简介没有该 key；
# - 旧 HTML 只认 p/br/div 且不能出现 Markdown 标记，避免把 `# 标题` 当 HTML 转义；
# - 所有输出都经过 NovelManuscript 的 TAGS/ATTRIBUTES 白名单 sanitizer。
class NovelMarkdown
  LEGACY_HTML_TAGS = %w[p br div].freeze
  MARKDOWN_MARKERS = /
    (?:\A|\n)\s{0,3}(?:\#{1,6}\s|[-+]\s|\d+\.\s|>\s|```) |
    \*\*|__|`|!?\[[^\]]*\]\([^)]+\)
  /x

  def self.render_markdown(text)
    sanitize_html(markdown_to_html(text.to_s))
  end

  def self.render_html(html)
    sanitize_html(html.to_s, tags: NovelManuscript::LEGACY_TAGS)
  end

  def self.render_chapter(chapter)
    if chapter.key?("markdown") && chapter["markdown"].is_a?(String)
      render_markdown(chapter["markdown"])
    else
      render_html(chapter["html"].to_s)
    end
  end

  def self.render_synopsis(data)
    text = data["synopsis"].to_s
    format = data["synopsis_format"].to_s
    if format == "markdown" || text.empty?
      render_markdown(text)
    elsif looks_like_html?(text) || text.match?(/<\s*(?:p|br|div)\b/i)
      # 旧简介可能带有 p 之外的合法内联标签（例如 strong）；新 Markdown
      # 永远走 synopsis_format="markdown"，不会被这个兼容分支截走。
      render_html(text)
    else
      render_markdown(text)
    end
  end

  def self.plain_text_for_chapter(chapter)
    Nokogiri::HTML5.fragment(render_chapter(chapter)).text
  end

  def self.sanitize_html(html, tags: NovelManuscript::TAGS)
    Rails::HTML5::SafeListSanitizer.new.sanitize(
      html,
      tags: tags,
      attributes: NovelManuscript::ATTRIBUTES,
    )
  end

  # 只有“纯 p/br/div 片段且没有 Markdown 标记”才算旧 HTML。
  # 所以 `<p>Hello</p>` 是 HTML；`# 标题`、`*强调*`、纯文本都不是。
  def self.looks_like_html?(text)
    value = text.to_s.strip
    return false if value.empty?
    return false if value.include?("#") || value.include?("*")
    return false if value.match?(MARKDOWN_MARKERS)

    fragment = Nokogiri::HTML5.fragment(value)
    elements = fragment.css("*")
    elements.any? && elements.all? { |node| LEGACY_HTML_TAGS.include?(node.name) }
  end

  # The toolbar uses inline HTML for underline, which Markdown does not define.
  class Renderer < Redcarpet::Render::HTML
    def raw_html(tag)
      tag if %w[<u> </u>].include?(tag.downcase)
    end
  end
  private_constant :Renderer

  def self.markdown_to_html(text)
    renderer = Renderer.new(
      filter_html: true,
      no_styles: true,
      safe_links_only: true,
      hard_wrap: true,
    )
    Redcarpet::Markdown.new(
      renderer,
      autolink: true,
      fenced_code_blocks: true,
      strikethrough: true,
      tables: true,
      no_intra_emphasis: true,
      lax_spacing: true,
    ).render(text)
  end
  private_class_method :markdown_to_html
end
