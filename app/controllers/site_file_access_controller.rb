# frozen_string_literal: true

class SiteFileAccessController < ApplicationController
  skip_before_action :require_site_account, :check_valid_username

  def show
    return head :forbidden if IpBan.is_banned?(CurrentUser.ip_addr)

    original = request.headers["X-Site-Original-URI"].to_s
    path, query = original.split("?", 2)
    path = Rack::Utils.unescape_path(path.to_s)
    head allowed?(path, query) ? :no_content : :forbidden
  end

  private

  def allowed?(path, query)
    return CurrentUser.user.is_logged_in? if path == "/tags/autocomplete.json" || path.start_with?("/p6-douyin/")
    return false unless path.start_with?("/data/") && path.split("/").none? { |segment| segment.in?(%w[. ..]) }

    relative = path.delete_prefix("/data/")
    return CurrentUser.user.is_admin? if relative.start_with?("db_export/")
    return true if relative.match?(%r{\A(?:avatars|mascots)/[a-zA-Z0-9_.-]+\z})

    protected_file = relative.start_with?("deleted/", "staff_files/", "replacements/")
    if protected_file
      return false unless CurrentUser.user.is_logged_in?
      return false unless Rack::Utils.parse_query(query.to_s)["uid"] == CurrentUser.id.to_s
      return CurrentUser.user.is_staff? if relative.start_with?("staff_files/")
      if relative.start_with?("replacements/")
        id = File.basename(relative, ".*").delete_suffix("_thumb")
        return visible_post?(PostReplacement.find_by(storage_id: id)&.post)
      end
    end

    relative = relative.delete_prefix("download/").delete_prefix("deleted/")
    checksum = relative[%r{\A(?:(?:preview|sample|crop)/)?(?:[0-9a-f]{2}/[0-9a-f]{2}/)?([0-9a-f]{32})(?:_[a-zA-Z0-9_-]+)?\.[a-zA-Z0-9]+\z}, 1]
    checksum.present? && visible_post?(Post.find_by(md5: checksum))
  end

  def visible_post?(post)
    post && post.visible? && Security::Lockdown.post_visible?(post, CurrentUser.user)
  end
end
