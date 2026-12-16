# frozen_string_literal: true

require "digest"
require "fileutils"
require "find"

module CI
  # 対象プロジェクトの写しを作る。git は使わない（Agent が書き換えられる .git/config で、ホストのコマンドが動きうる）。
  # 写している間の変更の検出は、段階 5b で足す。
  class SourceSnapshot
    # "/" を含むものは対象プロジェクトの直下から、含まないものはどの深さでも当てはめる。
    DEFAULT_EXCLUDES = %w[
      .git .agent-bridge node_modules .env* .DS_Store
      /vendor/bundle /log /tmp /storage /coverage /config/master.key /config/credentials/*.key
    ].freeze

    def initialize(excludes: DEFAULT_EXCLUDES)
      @excludes = excludes
    end

    # 写しを作り、パス・実行権限・内容から計算したハッシュ値を返す。
    def copy(from, to)
      FileUtils.mkdir_p(to)
      digest = Digest::SHA256.new
      each_entry(from) do |relative, stat|
        source = File.join(from, relative)
        dest = File.join(to, relative)
        if stat.directory? then FileUtils.mkdir_p(dest)
        elsif stat.symlink? then add(digest, relative, "link", copy_link(source, dest))
        elsif stat.file? then add(digest, relative, stat.executable? ? "exec" : "file", copy_file(source, dest, stat))
        end
      end
      "sha256:#{digest.hexdigest}"
    end

    private

    def each_entry(root)
      entries = []
      Find.find(root) do |path|
        next if path == root

        relative = path.delete_prefix("#{root}/")
        Find.prune if excluded?(relative)
        entries << [relative, File.lstat(path)]
      end
      entries.sort_by(&:first).each { |relative, stat| yield relative, stat }
    end

    def excluded?(relative)
      @excludes.any? do |pattern|
        if pattern.include?("/")
          File.fnmatch?(pattern.delete_prefix("/"), relative, File::FNM_PATHNAME | File::FNM_DOTMATCH)
        else
          File.fnmatch?(pattern, File.basename(relative), File::FNM_DOTMATCH)
        end
      end
    end

    def add(digest, *fields) = fields.each { |field| digest << field.bytesize.to_s << ":" << field }

    def copy_link(source, dest)
      File.readlink(source).tap { |target| File.symlink(target, dest) }
    end

    # 調べた後にリンクへ差し替えられても、たどらない。
    def copy_file(source, dest, stat)
      File.open(source, File::RDONLY | File::NOFOLLOW) do |input|
        File.open(dest, "wb", stat.mode & 0o777) { |output| IO.copy_stream(input, output) }
      end
      Digest::SHA256.file(dest).hexdigest
    end
  end
end
