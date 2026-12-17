# frozen_string_literal: true

require "digest"
require "fileutils"
require "find"

module CI
  # 対象プロジェクトの写しを作る。git は使わない（Agent が書き換えられる .git/config で、ホストのコマンドが動きうる）。
  class SourceSnapshot
    class Failed < StandardError; end

    Copy = Data.define(:fingerprint, :consistency)

    # "/" を含むものは対象プロジェクトの直下から、含まないものはどの深さでも当てはめる。
    DEFAULT_EXCLUDES = %w[
      .git .agent-bridge node_modules .env* .DS_Store /.claude/worktrees
      /vendor/bundle /log /tmp /storage /coverage /config/master.key /config/credentials/*.key
    ].freeze

    def initialize(excludes: DEFAULT_EXCLUDES)
      @excludes = excludes
    end

    # 写しを作る。写している間に元が変わったら 1 回だけやり直し、それでも変われば changed とする。
    def copy(from, to)
      first = attempt(from, to)
      first.consistency == "verified" ? first : attempt(from, to)
    rescue SystemCallError => e
      raise Failed, e.message
    end

    private

    def attempt(from, to)
      FileUtils.rm_rf(to)
      FileUtils.mkdir_p(to)
      before = entries(from)
      digest = Digest::SHA256.new
      before.each { |relative, stat| copy_entry(digest, from, to, relative, stat) }
      same = signature(before) == signature(entries(from))
      Copy.new(fingerprint: "sha256:#{digest.hexdigest}", consistency: same ? "verified" : "changed")
    end

    def copy_entry(digest, from, to, relative, stat)
      source = File.join(from, relative)
      dest = File.join(to, relative)
      if stat.directory? then FileUtils.mkdir_p(dest)
      elsif stat.symlink? then add(digest, relative, "link", copy_link(source, dest))
      elsif stat.file? then add(digest, relative, stat.executable? ? "exec" : "file", copy_file(source, dest, stat))
      end
    rescue Errno::ENOENT, Errno::ELOOP, Errno::EINVAL
      nil # 写す前に消えたか、種類が変わった。後の比較で changed になる
    end

    # フォルダの更新時刻は、除外したファイルの変更でも変わるので比べない。
    def signature(entries)
      entries.map { |path, s| [path, s.ftype, s.mode, *([s.size, s.mtime, s.ino] unless s.directory?)] }
    end

    def entries(root)
      found = []
      Find.find(root) do |path|
        next if path == root

        relative = path.delete_prefix("#{root}/")
        Find.prune if excluded?(relative)
        found << [relative, File.lstat(path)]
      rescue Errno::ENOENT
        next # 一覧を作る間に消えた
      end
      found.sort_by(&:first)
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
