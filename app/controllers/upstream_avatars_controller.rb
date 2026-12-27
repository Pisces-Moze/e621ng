# frozen_string_literal: true

class UpstreamAvatarsController < ApplicationController
  skip_before_action :require_site_account, only: :show
  before_action -> { require_site_account(public_read: true) }, only: :show

  def show
    user = User.where.not(upstream_id: nil).find(params[:id])
    path = UpstreamMirror::Avatars.path_for(user, fetch: UpstreamMirror::Client.enabled?)
    if path.is_a?(UpstreamMirror::ObjectStore::Asset)
      mime = UpstreamMirror::MediaCache::TYPES.fetch(File.extname(path.key).delete_prefix("."), "application/octet-stream")
      response.headers["Content-Length"] = path.bytes.to_s
      response.headers["Content-Type"] = mime
      self.response_body = Enumerator.new { |stream| path.store.read(path) { |chunk| stream << chunk } }
    elsif path
      send_file path, type: Marcel::MimeType.for(Pathname.new(path)), disposition: "inline"
    elsif user.upstream_profile_checked_at? && user.upstream_profile["avatar_id"].blank?
      initials(user)
    else
      pending
    end
  rescue UpstreamMirror::Client::Error, SystemCallError => error
    Rails.logger.info("Upstream avatar #{user&.id}: #{error.class}")
    pending
  end

  private

  def initials(user)
    initial = ERB::Util.html_escape(user.pretty_name.strip.first.to_s.upcase.presence || "?")
    svg = <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">
        <rect width="100" height="100" fill="#303743"/>
        <text x="50" y="50" fill="#fff" font-family="sans-serif" font-weight="600" font-size="52" text-anchor="middle" dominant-baseline="central">#{initial}</text>
      </svg>
    SVG
    send_data svg, type: "image/svg+xml", disposition: "inline"
  end

  def pending
    response.headers["Retry-After"] = "5"
    head :service_unavailable
  end
end
