# frozen_string_literal: true

class NovelTag < ApplicationRecord
  has_many :novel_taggings
  has_many :novels, through: :novel_taggings

  validates :description, length: { maximum: 2_000 }

  def self.normalize_name(name)
    name.to_s.unicode_normalize(:nfkc).strip.downcase
  end

  def self.name_allowed?(name)
    name.match?(/\A[^[:space:]\p{C}:!~*?{},]+\z/) && !name.start_with?("-") && name.bytesize <= 160
  end
end
