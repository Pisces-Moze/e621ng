# frozen_string_literal: true

class NovelReview < ApplicationRecord
  belongs_to :novel
  belongs_to :reviewer, class_name: "User"

  ACTIONS = %w[approve reject submit].freeze

  validates :action, inclusion: { in: ACTIONS }
  validates :from_status, :to_status, presence: true
end
