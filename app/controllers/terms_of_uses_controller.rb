# frozen_string_literal: true

class TermsOfUsesController < ApplicationController
  skip_before_action :require_site_account, only: %i[show accept]
  respond_to :html, only: [:show]
  before_action :admin_only, only: %i[clear_cache bump_version]

  def show
    @page_name = "e621:terms_of_service"
    @content = helpers.tos_content
    @version = Setting.tos_version
  end

  def accept
    if params[:state] == "accepted" && params[:age] == "on" && params[:terms] == "on"
      cookies.permanent[:tos_accepted] = Setting.tos_version
      if params[:announcement].present? && NewsUpdate.recent&.acknowledgement_key == params[:announcement]
        cookies.permanent[:site_announcement_seen] = { value: params[:announcement], httponly: true, same_site: :lax }
      end
      redirect_back fallback_location: root_path
    else
      redirect_back fallback_location: root_path, alert: "You must accept the TOU and confirm that you are at least 18 years old to use this site."
    end
  end

  def clear_cache
    ApplicationHelper.clear_tos_cache
    flash[:notice] = "Terms of use cache cleared"
    redirect_to terms_of_use_path
  end

  def bump_version
    new_version = Setting.tos_version.to_i + 1
    Setting.tos_version = new_version
    ApplicationHelper.clear_tos_cache
    flash[:notice] = "Terms of use version bumped to #{new_version}"
    redirect_to terms_of_use_path
  end
end
