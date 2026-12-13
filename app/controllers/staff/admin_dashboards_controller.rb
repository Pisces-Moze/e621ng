# frozen_string_literal: true

module Staff
  class AdminDashboardsController < ApplicationController
    before_action :admin_only
    layout "mirror_admin"

    def show
      @dashboard = AdminDashboard.new
      @section = params[:section] == "novels" ? "novels" : "media"
      @profile_query = params[:account].to_s.strip.first(100)
      @profile_user = @profile_query.empty? ? CurrentUser.user : User.find_by_name(@profile_query)
      @profile_user = nil if @profile_user&.upstream_id.present?
    end
  end
end
