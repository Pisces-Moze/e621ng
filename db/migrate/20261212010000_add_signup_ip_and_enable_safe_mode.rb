# frozen_string_literal: true

class AddSignupIpAndEnableSafeMode < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :signup_ip_addr, :inet
    add_index :users, :signup_ip_addr, where: "signup_ip_addr IS NOT NULL"
    # The twentieth bit is enable_safe_mode. Existing invitees keep their grants.
    execute <<~SQL
      UPDATE users SET bit_prefs = bit_prefs | 524288
      WHERE id IN (SELECT used_by_id FROM site_invitations WHERE used_at IS NOT NULL AND revoked_at IS NULL)
    SQL
  end

  def down
    remove_column :users, :signup_ip_addr
  end
end
