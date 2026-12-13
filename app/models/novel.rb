# frozen_string_literal: true

class Novel < ApplicationRecord
  class EditConflict < StandardError; end

  default_scope { where(deleted_at: nil) }

  belongs_to :author, class_name: "User"
  belongs_to :reviewer, class_name: "User", optional: true
  has_many :covers, class_name: "NovelCover", dependent: :delete_all
  has_many :comments, class_name: "NovelComment", dependent: :delete_all
  has_many :engagements, class_name: "NovelEngagement", dependent: :delete_all
  has_many :novel_taggings, dependent: :delete_all
  has_many :novel_tags, through: :novel_taggings
  has_many :reviews, class_name: "NovelReview"

  scope :with_deleted, -> { unscope(where: :deleted_at) }
  scope :deleted, -> { unscope(where: :deleted_at).where.not(deleted_at: nil) }

  scope :published, -> { where.not(published_at: nil) }
  scope :published_at_visible_ratings, -> { published.where(published_rating: available_ratings.keys) }
  scope :readable, -> {
    CurrentUser.user&.is_logged_in? ? published_at_visible_ratings : published_at_visible_ratings.where(guest_readable: true)
  }
  scope :awaiting_review, -> { where(review_status: "pending") }
  scope :summaries, -> { select(:id, :author_id, :published_cover_id, :published_at, :published_rating, Arel.sql("published_data - 'body' - 'chapters' AS published_data")) }

  STATUS = { "draft" => "草稿", "pending" => "待审核", "published" => "已发布", "rejected" => "已退回" }.freeze
  CONTENT_RATINGS = { "s" => "安全", "q" => "可疑", "e" => "限制" }.freeze
  TAG_CATEGORIES = {
    "general" => "通用", "genre" => "题材", "artist" => "创作者", "copyright" => "系列",
    "character" => "角色", "species" => "物种", "lore" => "设定", "meta" => "其他",
  }.freeze
  TAG_FIELDS = TAG_CATEGORIES.keys.index_with { |category| category == "general" ? "tags" : "tags_#{category}" }.freeze
  MAX_TAGS_PER_CATEGORY = 12
  LIMITS = { "title" => 100, "synopsis" => 2_000, "body" => 300_000, "content_rating" => 1, "author_url" => 500 }.merge(TAG_FIELDS.values.index_with(300)).freeze
  EDITOR_FIELDS = (LIMITS.keys + ["guest_readable"]).freeze
  FIELD_LABELS = { "title" => "书名", "synopsis" => "简介", "body" => "正文", "content_rating" => "内容分级", "author_url" => "作者链接" }
                 .merge(TAG_FIELDS.to_h { |category, field| [field, "#{TAG_CATEGORIES.fetch(category)}标签"] }).freeze
  AUTHOR_URL_MAX = 500

  def self.valid_author_url?(value)
    text = value.to_s.strip
    return true if text.empty?
    return false if text.length > AUTHOR_URL_MAX
    return false unless text.match?(/\Ahttps?:\/\/[^\s"'<>]+\z/i)

    uri = URI.parse(text)
    %w[http https].include?(uri.scheme&.downcase) && uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    false
  end

  def self.author_url_host(value)
    return nil unless valid_author_url?(value)

    URI.parse(value.to_s.strip).host
  rescue URI::InvalidURIError
    nil
  end

  def title
    published_data&.fetch("title", nil) || draft["title"] || "未命名"
  end

  def self.available_ratings
    CurrentSite.safe_mode? || CurrentUser.safe_mode? ? CONTENT_RATINGS.slice("s") : CONTENT_RATINGS
  end

  def draft_rating
    draft["content_rating"].presence || published_rating
  end

  def tag_groups
    published_data["tag_groups"] || { "general" => published_data.fetch("tags", []) }
  end

  # 线上已有发布版本，但当前保存的是未发布/待审修订。
  def draft_revision?
    published_at.present? && review_status != "published"
  end

  def soft_delete!
    update!(deleted_at: Time.current)
  end

  def restore!
    update!(deleted_at: nil)
  end

  def deleted?
    deleted_at.present?
  end

  def draft_tag_groups
    TAG_FIELDS.transform_values { |field| self.class.parse_tags(draft[field]) }.reject { |_, names| names.empty? }
  end

  def self.word_count(text)
    text.scan(/\p{Han}/).size + text.gsub(/\p{Han}/, " ").scan(/[\p{L}\p{N}]+/).size
  end

  def save_draft!(fields, version:, upload:, submit:, chapters_json: nil, remove_cover: false)
    with_lock do
      check_version!(version)
      raise EditConflict, "稿件正在审核，审核结束后可以继续修改。" if review_status == "pending"

      previous_status = review_status
      synopsis_changed = fields.key?("synopsis") && fields["synopsis"].to_s != draft["synopsis"].to_s
      data = draft.merge(fields.except("guest_readable"))
      if fields.key?("guest_readable")
        case fields["guest_readable"].to_s
        when "1", "true" then self.guest_readable = true
        when "0", "false" then self.guest_readable = false
        else errors.add(:guest_readable, "请选择是否允许访客浏览。")
        end
      end
      data["synopsis_format"] = "markdown" if synopsis_changed || draft["synopsis_format"] == "markdown"
      if data.key?("author_url")
        data["author_url"] = data["author_url"].to_s.strip
        unless self.class.valid_author_url?(data["author_url"])
          errors.add(:base, "作者链接只支持 http/https，且最多 500 个字符。")
        end
      end
      if chapters_json
        data["chapters"] = NovelManuscript.parse(chapters_json)
        data.delete("body")
      elsif fields.key?("body") && draft.key?("chapters")
        raise EditConflict, "请使用章节编辑器修改这份稿件。"
      end
      LIMITS.each do |key, max|
        next if data.fetch(key, "").size <= max

        errors.add(:base, "#{FIELD_LABELS.fetch(key)}最多 #{max} 个字符。")
      end
      if data["content_rating"].present? && !CONTENT_RATINGS.key?(data["content_rating"])
        errors.add(:base, "内容分级无效。")
      end
      if submit
        errors.add(:base, "请先选择内容分级。") unless CONTENT_RATINGS.key?(data["content_rating"].presence || published_rating)
        chapters = NovelManuscript.from(data)
        if data["title"].blank? || data["synopsis"].blank? ||
           chapters.any? { |chapter| chapter["title"].blank? || NovelManuscript.text(chapter).blank? }
          errors.add(:base, "送审前请填写书名、简介和每章的标题与正文。")
        end
        TAG_FIELDS.each_value do |field|
          names = self.class.tag_tokens(data[field])
          if names.any? { |name| !NovelTag.name_allowed?(name) }
            errors.add(:base, "#{FIELD_LABELS.fetch(field)}含有无效标签，请检查符号或长度。")
          elsif names.size > MAX_TAGS_PER_CATEGORY
            errors.add(:base, "#{FIELD_LABELS.fetch(field)}最多 #{MAX_TAGS_PER_CATEGORY} 个。")
          else
            data[field] = names.join(" ")
          end
        end
      end
      raise ActiveRecord::RecordInvalid.new(self) if errors.any?

      prior_cover = draft_cover_id
      if upload
        self.draft_cover_id = NovelCover.store!(self, upload).id
      elsif remove_cover
        self.draft_cover_id = nil
      end
      self.draft = data
      if submit
        assign_attributes(review_status: "pending", submitted_at: Time.current, reviewer: nil, review_note: nil)
      elsif will_save_change_to_draft? || will_save_change_to_draft_cover_id?
        self.review_status = "draft" if review_status == "published"
      end
      save!
      if submit
        reviews.create!(
          reviewer_id: author_id,
          action: "submit",
          note: nil,
          from_status: previous_status,
          to_status: "pending",
        )
      end
      if prior_cover && prior_cover != draft_cover_id && prior_cover != published_cover_id
        covers.where(id: prior_cover).delete_all
      end
    end
  rescue NovelManuscript::Invalid => error
    errors.add(:base, error.message)
    raise ActiveRecord::RecordInvalid.new(self)
  end

  def review!(user, version:, approve:, note:, content_rating: nil)
    with_lock do
      check_version!(version)
      raise EditConflict, "这份稿件已处理。" unless review_status == "pending"
      if user.id == author_id && !(approve && user.is_admin?)
        raise EditConflict, "只有管理员可以审核通过自己的稿件。"
      end
      raise EditConflict, "退回时请填写原因。" unless approve || note.present?

      previous_status = review_status
      self.reviewer = user
      self.review_note = note
      self.review_status = approve ? "published" : "rejected"
      if approve
        rating = content_rating.presence || draft_rating
        raise EditConflict, "请确认内容分级。" unless CONTENT_RATINGS.key?(rating)

        self.published_rating = rating
        self.draft = draft.merge("content_rating" => rating)
        groups = draft_tag_groups
        self.published_data = draft.slice("title", "synopsis", "synopsis_format", "author_url", "body", "chapters").merge(
          "tags" => groups.values.flatten.uniq,
          "tag_groups" => groups,
          "word_count" => NovelManuscript.word_count(NovelManuscript.from(draft))
        )
        self.published_at = Time.current
        previous_cover = published_cover_id
        self.published_cover_id = draft_cover_id
        self.novel_tags = groups.flat_map do |category, names|
          names.sort.map { |name| NovelTag.create_or_find_by!(category: category, name: name) }
        end
      end
      save!
      reviews.create!(
        reviewer: user,
        action: approve ? "approve" : "reject",
        note: note,
        from_status: previous_status,
        to_status: review_status,
      )
      covers.where(id: previous_cover).delete_all if previous_cover && previous_cover != draft_cover_id
    end
  end

  def self.parse_tags(value)
    tag_tokens(value).select { |name| NovelTag.name_allowed?(name) }.first(MAX_TAGS_PER_CATEGORY)
  end

  def self.tag_tokens(value)
    NovelTag.normalize_name(value).split(/[[:space:],]+/).uniq
  end

  def self.chapters(body)
    result = [{ title: "正文", body: +"" }]
    body.each_line do |line|
      if (match = /\A##\s+(.+?)\s*\z/.match(line))
        result.pop if result.one? && result.first[:body].blank?
        result << { title: match[1], body: +"" }
      else
        result.last[:body] << line
      end
    end
    result
  end

  private

  def check_version!(version)
    raise EditConflict, "另一处已保存更新。请先复制当前文字，再刷新页面。" unless version.to_s == lock_version.to_s
  end
end
