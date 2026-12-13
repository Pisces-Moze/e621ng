# frozen_string_literal: true

class NovelComment < ApplicationRecord
  belongs_to :novel
  belongs_to :user

  normalizes :body, with: ->(body) { body.strip }
  validates :body, presence: true, length: { maximum: 2_000 }
end
