# frozen_string_literal: true

module Middleware
  class PrivateMedia
    def initialize(app)
      @app = app
    end

    def call(env)
      path = Pathname.new(Rack::Utils.unescape_path(env.fetch("PATH_INFO", ""))).cleanpath.to_s
      if path.match?(%r{\A/+data(?:/|\z)})
        return [403, { "content-type" => "text/plain", "cache-control" => "no-store" }, ["Forbidden"]]
      end

      @app.call(env)
    end
  end
end
