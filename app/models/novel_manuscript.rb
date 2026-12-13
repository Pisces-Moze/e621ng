# frozen_string_literal: true

class NovelManuscript
  TAGS = %w[p br strong em s u h1 h2 h3 h4 blockquote ul ol li hr a code pre img].freeze
  LEGACY_TAGS = (TAGS - %w[img]).freeze
  ATTRIBUTES = %w[href title rel target src alt width height loading class].freeze
  MAX_CHAPTERS = 200
  MAX_JSON = 1_200_000

  class Invalid < StandardError; end

  def self.parse(json)
    raise Invalid, "稿件过长。" if json.bytesize > MAX_JSON

    chapters = JSON.parse(json)
    unless chapters.is_a?(Array) && chapters.size.between?(1, MAX_CHAPTERS)
      raise Invalid, "每部小说须保留 1 至 #{MAX_CHAPTERS} 章。"
    end

    ids = Set.new
    sanitizer = Rails::HTML5::SafeListSanitizer.new
    chapters.map do |chapter|
      unless chapter.is_a?(Hash) && chapter["id"].is_a?(String) &&
             /\A(?:[a-f0-9]{32}|legacy-[1-9]\d{0,2})\z/.match?(chapter["id"]) &&
             ids.add?(chapter["id"]) && chapter["title"].is_a?(String) &&
             (chapter["markdown"].is_a?(String) || chapter["html"].is_a?(String))
        raise Invalid, "章节数据无效，请刷新编辑器后重试。"
      end

      title = chapter["title"].strip
      raise Invalid, "章节标题最多 100 个字符。" if title.length > 100

      if chapter["markdown"].is_a?(String)
        { "id" => chapter["id"], "title" => title, "markdown" => chapter["markdown"] }
      else
        {
          "id" => chapter["id"], "title" => title,
          "html" => sanitizer.sanitize(chapter["html"], tags: LEGACY_TAGS, attributes: ATTRIBUTES),
        }
      end
    end
  rescue JSON::ParserError
    raise Invalid, "无法读取章节数据。"
  end

  def self.from(data)
    data.fetch("chapters") do
      Novel.chapters(data.fetch("body", "")).map.with_index(1) do |chapter, index|
        html = chapter.fetch(:body).split("\n", -1).map { |line| "<p>#{ERB::Util.html_escape(line)}</p>" }.join
        { "id" => "legacy-#{index}", "title" => chapter.fetch(:title), "html" => html }
      end
    end
  end

  def self.text(chapter)
    NovelMarkdown.plain_text_for_chapter(chapter)
  end

  def self.word_count(chapters)
    chapters.sum { |chapter| Novel.word_count(text(chapter)) }
  end
end
