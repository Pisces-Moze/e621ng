# frozen_string_literal: true

module Staff
  class SiteInvitationsController < ApplicationController
    before_action :admin_only
    before_action :requires_reauthentication
    layout "mirror_admin"

    def index
      load_invitations
    end

    def create
      @issued_code = SiteInvitation.issue!(CurrentUser.user)
      load_invitations
      render :index, status: :created
    end

    def update_validity
      hours = Integer(params[:validity_hours].to_s, 10, exception: false)
      if hours && (1..8760).cover?(hours)
        Setting.invitation_validity_hours = hours
        redirect_to staff_site_invitations_path, notice: "已保存新邀请码的有效期。", status: :see_other
      else
        redirect_to staff_site_invitations_path, alert: "请输入 1 到 8760 之间的整小时数。", status: :see_other
      end
    end

    def destroy
      invitation = SiteInvitation.find(params[:id])
      revoked = invitation.with_lock do
        invitation.update!(revoked_at: Time.current) unless invitation.revoked_at?
      end
      message = revoked ? { notice: "已撤回邀请码或账号授权。" } : { alert: "该邀请码授权已撤回。" }
      redirect_to staff_site_invitations_path, **message, status: :see_other
    end

    private

    def load_invitations
      @validity_hours = Setting.invitation_validity_hours
      @account = params[:account].to_s.strip.first(100)
      invitations = SiteInvitation.where(revoked_at: nil).or(SiteInvitation.where.not(used_at: nil))
      if @account.present?
        invitations = invitations.where(used_by_id: User.where("lower(name) = ?", @account.downcase).select(:id))
      end
      @invitations = invitations.includes(:created_by, :used_by).order(id: :desc).paginate(params[:page], limit: 50)
    end
  end
end
