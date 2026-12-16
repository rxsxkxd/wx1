# frozen_string_literal: true

require "json"

module CI
  # Agent が置いた要求ファイルの読み込みと検査。
  class Request
    # 断る理由。data は読めた範囲の内容（JSON として読めなければ nil）。
    class Invalid < StandardError
      attr_reader :data

      def initialize(message, data = nil)
        super(message[0, 300])
        @data = data
      end
    end

    # JSON として読めない。書きかけかもしれない。
    class Unreadable < Invalid; end

    MAX_BYTES = 64 * 1024
    MAX_PATHS = 200
    KEYS = %w[protocol_version id action profile scope].freeze

    attr_reader :id, :data

    # ファイルがなければ Errno::ENOENT のまま返す。
    def self.read(path, profiles:)
      raise Invalid, "request must be a regular file" unless File.lstat(path).file?

      # 調べた後に差し替えられても、リンクをたどらず、名前付きパイプでも止まらない。
      text = File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |f| f.read(MAX_BYTES + 1) }.to_s
      raise Invalid, "request is larger than #{MAX_BYTES} bytes" if text.bytesize > MAX_BYTES

      new(File.basename(path, ".json"), JSON.parse(text.force_encoding(Encoding::UTF_8)), profiles:)
    rescue JSON::ParserError, EncodingError => e
      raise Unreadable, "request is not valid JSON: #{AtomicFile.scrub(e.message)}"
    rescue Errno::ENOENT
      raise
    rescue SystemCallError => e
      raise Invalid, e.message
    end

    def initialize(id, data, profiles:)
      @id = id
      @data = data
      check(data.is_a?(Hash), "request must be an object")
      check((data.keys - KEYS).empty?, "unknown fields: #{(data.keys - KEYS).join(", ")}")
      check(data["protocol_version"] == 1, "protocol_version must be 1")
      check(data["id"] == id, "id must match the file name")
      check(data["action"] == "test", "action must be \"test\"")
      check(profiles.include?(data["profile"]), "profile must be one of: #{profiles.join(", ")}")
      check_scope(data["scope"])
    end

    private

    def check(condition, message)
      raise Invalid.new(message, @data) unless condition
    end

    def check_scope(scope)
      check(scope.is_a?(Hash), "scope must be an object")
      case scope["type"]
      when "all" then check(scope.keys == ["type"], "scope \"all\" takes no other fields")
      when "files"
        check(scope.keys.sort == %w[paths type], "scope \"files\" takes only paths")
        check_paths(scope["paths"])
        # 実行できるのは段階 5c から。無視してすべてを動かすと、範囲を取り違えた結果になる。
        check(false, "scope \"files\" is not supported yet")
      else check(false, "scope type must be \"all\" or \"files\"")
      end
    end

    def check_paths(paths)
      check(paths.is_a?(Array) && paths.size.between?(1, MAX_PATHS), "paths must have 1 to #{MAX_PATHS} items")
      paths.each do |path|
        check(path.is_a?(String) && !path.empty? && !path.include?("\0"), "path must be a string")
        check(!path.start_with?("/", "-") && !path.split("/").include?(".."), "path is not allowed: #{path}")
      end
    end
  end
end
