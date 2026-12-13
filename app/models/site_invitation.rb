# frozen_string_literal: true

class SiteInvitation < ApplicationRecord
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :used_by, class_name: "User", optional: true

  def self.issue!(admin)
    code = SecureRandom.hex(24)
    create!(code_digest: Digest::SHA256.hexdigest(code), code_hint: code.last(8), created_by: admin,
            expires_at: Setting.invitation_validity_hours.hours.from_now)
    code
  end

  def self.safe_mode_authorized?(user)
    user.is_logged_in? && where(used_by_id: user.id, revoked_at: nil).where.not(used_at: nil).exists?
  end

  # A successful settings update and a code redemption must commit together.
  def self.find_usable_for_update(input)
    return unless input.is_a?(String) && input.strip.match?(/\A[0-9a-f]{48}\z/i)

    code = input.strip.downcase
    invitation = lock.find_by(code_digest: Digest::SHA256.hexdigest(code))
    invitation if invitation&.status == :available
  end

  def status
    return :revoked if revoked_at?
    return :used if used_at?
    return :expired unless expires_at.future?

    :available
  end
end
