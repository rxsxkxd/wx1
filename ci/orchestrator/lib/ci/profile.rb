# frozen_string_literal: true

require "yaml"

module CI
  # 管理者が用意する、ジョブの実行内容の定義。
  class Profile
    class Invalid < StandardError; end

    Test = Data.define(:image, :command, :env, :cpus, :memory_mb, :report, :paths)
    Service = Data.define(:name, :image, :command, :env, :cpus, :memory_mb, :ready_command, :ready_timeout_sec)

    NAME = /\A[a-z0-9][a-z0-9_-]*\z/

    attr_reader :name, :timeout_sec, :test, :services

    # 名前だけを受け取る。dir の外のファイルは読めない。
    def self.load(dir, name)
      raise Invalid, "invalid profile name: #{name.inspect}" unless NAME.match?(name.to_s)

      path = File.join(dir, "#{name}.yml")
      raise Invalid, "profile not found: #{name}" unless File.file?(path)

      new(YAML.safe_load_file(path))
    rescue KeyError, Psych::Exception => e
      raise Invalid, "#{name}: #{e.message}"
    end

    def initialize(data)
      @name = data.fetch("name")
      @timeout_sec = data.fetch("timeout_sec")
      t = data.fetch("test")
      @test = Test.new(image: t.fetch("image"), command: t.fetch("command"), env: t.fetch("env", {}),
                       cpus: t.fetch("cpus"), memory_mb: t.fetch("memory_mb"), report: t.fetch("report"),
                       paths: t.fetch("paths", []))
      raise Invalid, "test.paths must be a list of strings" unless @test.paths.is_a?(Array) && @test.paths.all?(String)

      @services = data.fetch("services", {}).map do |name, s|
        ready = s.fetch("ready")
        Service.new(name:, image: s.fetch("image"), command: s["command"], env: s.fetch("env", {}),
                    cpus: s.fetch("cpus"), memory_mb: s.fetch("memory_mb"),
                    ready_command: ready.fetch("command"), ready_timeout_sec: ready.fetch("timeout_sec"))
      end
    end

    # ファイルを指定した実行を受け付けるか。
    def accepts_paths? = test.paths.any?

    # 指定してよいパスか。test.paths は「spec/**/*_spec.rb」のような形の一覧。
    def accepts_path?(path) = test.paths.any? { |pattern| File.fnmatch?(pattern, path, File::FNM_PATHNAME) }

    # paths があれば、test.command の後ろに付ける。
    def test_command(paths)
      refused = paths.reject { |path| accepts_path?(path) }
      raise Invalid, "paths are not allowed by the profile: #{refused.join(", ")}" if refused.any?

      test.command + paths
    end

    # テストの環境変数の {{services.<名前>.address}} を、実際の接続先に置き換える。
    def test_env(addresses)
      test.env.transform_values do |value|
        value.to_s.gsub(/\{\{services\.([^.}]+)\.address\}\}/) do
          addresses.fetch($1) { raise Invalid, "unknown service: #{$1}" }
        end
      end
    end
  end
end
