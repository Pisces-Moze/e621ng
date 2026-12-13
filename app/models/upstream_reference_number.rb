# frozen_string_literal: true

module UpstreamReferenceNumber
  extend ActiveSupport::Concern

  class_methods do
    def find_reference_number(value)
      if (local_id = /\A~local-(\d+)\z/.match(value))
        find(local_id[1])
      elsif /\A\d+\z/.match?(value)
        find_by(upstream_id: value) || where(upstream_id: nil).find(value)
      end
    end
  end

  def to_param
    return unless persisted?

    (self[:upstream_id]&.to_s if has_attribute?(:upstream_id)) || "~local-#{id}"
  end

  def reference_json
    as_json.merge("id" => upstream_id || id, "public_id" => to_param)
  end
end
