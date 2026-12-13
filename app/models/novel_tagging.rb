# frozen_string_literal: true

class NovelTagging < ApplicationRecord
  belongs_to :novel
  belongs_to :novel_tag
end
