# frozen_string_literal: true

module Staff
  class DeletedNovelsController < ApplicationController
    before_action :admin_only
    layout "mirror_admin"

    def index
      @novels = Novel.with_deleted.where.not(deleted_at: nil)
                     .includes(:author).order(deleted_at: :desc).limit(200)
    end

    def update
      novel = Novel.with_deleted.where.not(deleted_at: nil).find(params[:id])
      novel.update!(deleted_at: nil)
      redirect_to staff_deleted_novels_path, notice: "已恢复《#{novel.title}》。", status: :see_other
    end
  end
end
