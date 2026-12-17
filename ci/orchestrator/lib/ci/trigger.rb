# frozen_string_literal: true

require "digest"
require "json"

module CI
  # 合図のファイル（.agent-bridge/run.json）。更新されたら、中身が同じでも 1 回実行する。
  # 中身は空でもよい。省いた profile と scope は既定で補う。
  class Trigger
    KEYS = %w[profile scope].freeze

    # 更新を見分ける値。時刻を引き継いで置き換えられても気づけるように、中身も含める。
    attr_reader :signature

    # ファイルがなければ nil。
    def self.read(path)
      stat = File.lstat(path)
      text = Request.read_text(path)
      new(stat, text, nil)
    rescue Request::Invalid => e
      new(stat, nil, e)
    rescue Errno::ENOENT
      nil
    end

    def initialize(stat, text, error)
      @text = text
      @error = error
      @signature = "#{stat.mtime.to_i}.#{stat.mtime.nsec}:#{Digest::SHA256.hexdigest(text.to_s)}"
    end

    # 受付に渡す要求にする。
    def request(id, profiles:, default_profile:)
      raise @error if @error

      given = @text.strip.empty? ? {} : Request.parse(@text)
      raise Request::Invalid.new("run.json must be an object", given) unless given.is_a?(Hash)

      unknown = given.keys - KEYS
      raise Request::Invalid.new("unknown fields: #{unknown.join(", ")}", given) if unknown.any?

      defaults = { "protocol_version" => 1, "id" => id, "action" => "test",
                   "profile" => default_profile, "scope" => { "type" => "all" } }
      Request.new(id, defaults.merge(given), profiles:)
    end
  end
end
