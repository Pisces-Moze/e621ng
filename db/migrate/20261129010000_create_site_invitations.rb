# frozen_string_literal: true

class CreateSiteInvitations < ActiveRecord::Migration[8.1]
  def change
    create_table :site_invitations do |t|
      t.string :code_digest, null: false, limit: 64, index: { unique: true }
      t.string :code_hint, null: false, limit: 8
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :used_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :expires_at, null: false
      t.datetime :used_at
      t.datetime :revoked_at
      t.timestamps
    end
  end
end
