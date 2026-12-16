# frozen_string_literal: true

require "json"

module CI
  # Agent が置いた要求ファイル。今は骨組みだけで、残りの検査は段階 5b で足す（dispatcher-design.md の「検査」）。
  class Request
    class Invalid < StandardError; end

    attr_reader :id, :data

    def self.read(path)
      data = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| JSON.parse(f.read) }
      new(File.basename(path, ".json"), data)
    rescue JSON::ParserError, SystemCallError => e
      raise Invalid, e.message
    end

    def initialize(id, data)
      raise Invalid, "invalid id: #{id.inspect}" unless Orchestrator::JOB_ID.match?(id)
      raise Invalid, "request must be an object" unless data.is_a?(Hash)
      raise Invalid, "id does not match the file name" unless data["id"] == id
      raise Invalid, "profile must be a string" unless data["profile"].is_a?(String)

      @id = id
      @data = data
    end
  end
end
