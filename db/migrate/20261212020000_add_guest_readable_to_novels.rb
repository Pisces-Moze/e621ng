# frozen_string_literal: true

class AddGuestReadableToNovels < ActiveRecord::Migration[8.1]
  def change
    add_column :novels, :guest_readable, :boolean, default: true, null: false
  end
end
