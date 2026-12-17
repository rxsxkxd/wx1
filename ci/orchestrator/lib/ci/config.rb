# frozen_string_literal: true

require "yaml"

module CI
  # 管理者が内部フォルダに置く設定（config.yml）とプロファイル。誤りがあれば起動しない。
  class Config
    class Invalid < StandardError; end

    RUNTIMES = { "docker" => Runtime::Docker, "apple" => Runtime::Apple }.freeze
    KEYS = %w[project_dir runtime excludes default_profile].freeze

    attr_reader :project_dir, :runtime, :excludes, :profiles_dir, :profiles, :default_profile

    # 内部フォルダ。ロックを 1 つにするため、場所は変えられない。
    def self.home = File.expand_path("~/Library/Application Support/ci-orchestrator")

    def initialize(home)
      data = load_yaml(File.join(home, "config.yml"))
      @project_dir = project_dir_from(data["project_dir"], home)
      @runtime = RUNTIMES.fetch(data["runtime"]) { raise Invalid, "runtime must be one of: #{RUNTIMES.keys.join(", ")}" }.new
      @excludes = SourceSnapshot::DEFAULT_EXCLUDES + excludes_from(data.fetch("excludes", []))
      @profiles_dir = File.join(home, "profiles")
      @profiles = load_profiles
      @default_profile = default_profile_from(data["default_profile"])
    end

    private

    def load_yaml(path)
      data = YAML.safe_load_file(path)
      raise Invalid, "#{path} must be a mapping" unless data.is_a?(Hash)

      unknown = data.keys - KEYS
      raise Invalid, "unknown keys in #{path}: #{unknown.join(", ")}" if unknown.any?

      data
    rescue SystemCallError, Psych::Exception => e
      raise Invalid, "#{path}: #{e.message}"
    end

    def project_dir_from(value, home)
      raise Invalid, "project_dir must be an absolute path to a directory" unless
        value.is_a?(String) && value.start_with?("/") && File.directory?(value)

      project = File.realpath(value)
      # 内部フォルダが対象プロジェクトの中にあると、Agent が書き換えられる。
      raise Invalid, "project_dir must not contain #{home}" if "#{File.realpath(home)}/".start_with?("#{project.chomp("/")}/")

      project
    end

    def excludes_from(value)
      raise Invalid, "excludes must be a list of strings" unless value.is_a?(Array) && value.all?(String)

      value
    end

    # 1 つしかなければ、それを既定にする。複数あって指定もなければ nil（合図の中身で指定する）。
    def default_profile_from(name)
      return (@profiles.keys.first if @profiles.size == 1) if name.nil?
      raise Invalid, "default_profile must be one of: #{@profiles.keys.join(", ")}" unless @profiles.key?(name)

      name
    end

    def load_profiles
      names = Dir.glob("*.yml", base: @profiles_dir).map { |file| File.basename(file, ".yml") }.sort
      raise Invalid, "no profiles in #{@profiles_dir}" if names.empty?

      names.to_h do |name|
        profile = Profile.load(@profiles_dir, name)
        raise Invalid, "#{name}.yml: name must be #{name}" unless profile.name == name

        [name, profile]
      end
    rescue Profile::Invalid => e
      raise Invalid, e.message
    end
  end
end
