# frozen_string_literal: true

require_relative "boot"
require "rails"
require "active_record/railtie"
Bundler.require(*Rails.groups)

module SampleApp
  class Application < Rails::Application
    config.load_defaults 8.0
  end
end
