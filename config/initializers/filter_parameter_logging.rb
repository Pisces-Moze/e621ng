# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += SensitiveParams.to_rails_filters
Rails.application.config.filter_parameters += %i[upstream_api_key access_key secret_key object_store]
# Invitation codes are bearer credentials for registration.
Rails.application.config.filter_parameters += %i[invite_code code_digest]
