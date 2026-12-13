# frozen_string_literal: true

class NovelCover < ApplicationRecord
  belongs_to :novel

  TYPES = %w[image/jpeg image/png image/webp].freeze
  MAX_BYTES = 3.megabytes
  MIN_WIDTH = 600
  MIN_HEIGHT = 800
  MAX_WIDTH = 3000
  MAX_HEIGHT = 4000
  RATIO = 0.75 # 宽 / 高，3:4 竖图
  RATIO_TOLERANCE = 0.02

  def self.store!(novel, upload)
    return fail!(novel, "封面须为 3 MB 内的 JPG、PNG 或 WebP。") unless upload.is_a?(ActionDispatch::Http::UploadedFile) && upload.size.between?(1, MAX_BYTES)

    type = Marcel::MimeType.for(upload.tempfile)
    return fail!(novel, "封面须为 3 MB 内的 JPG、PNG 或 WebP。") unless TYPES.include?(type)

    width, height = dimensions_of(upload)
    return fail!(novel, "无法读取封面尺寸，请换一张图片。") unless width && height

    unless (width.to_f / height - RATIO).abs <= RATIO_TOLERANCE
      return fail!(novel, "封面须为 3:4 竖图（当前 #{width}×#{height}），请使用裁切工具后再上传。")
    end
    if width < MIN_WIDTH || height < MIN_HEIGHT
      return fail!(novel, "封面尺寸过小（当前 #{width}×#{height}），至少需要 #{MIN_WIDTH}×#{MIN_HEIGHT}。")
    end
    if width > MAX_WIDTH || height > MAX_HEIGHT
      return fail!(novel, "封面尺寸过大（当前 #{width}×#{height}），最大 #{MAX_WIDTH}×#{MAX_HEIGHT}。")
    end

    upload.rewind
    novel.covers.create!(content_type: type, data: upload.read)
  end

  def self.fail!(novel, message)
    novel.errors.add(:base, message)
    raise ActiveRecord::RecordInvalid.new(novel)
  end

  def self.dimensions_of(upload)
    VipsCommand.dimensions(upload.tempfile.path)
  rescue StandardError
    nil
  end
end
