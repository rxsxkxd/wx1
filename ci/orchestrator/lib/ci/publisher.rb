# frozen_string_literal: true

require "fileutils"
require "find"

module CI
  # 共有フォルダへの書き込み。共有フォルダは Agent も書けるので、途中のフォルダがリンクなら書かない。
  class Publisher
    class Unsafe < StandardError; end

    attr_reader :requests_dir

    def initialize(bridge_dir)
      @bridge_dir = bridge_dir
      @requests_dir = ensure_dir("requests")
      ensure_dir("results")
    end

    def state(id, status)
      AtomicFile.write_json(File.join(ensure_dir("results", id), "state.json"), { "id" => id, "status" => status })
    end

    # result.json を最後に書く。Agent は、これがあることだけを終わった印に使う。
    def publish(id, result, artifacts_dir)
      dir = ensure_dir("results", id)
      copy_artifacts(id, artifacts_dir)
      AtomicFile.write_json(File.join(dir, "result.json"), result)
      state(id, result["status"])
    end

    # 写してよい成果物（通常のファイルだけ）の、artifacts_dir からの相対パス。
    def self.files(artifacts_dir)
      return [] unless Dir.exist?(artifacts_dir)

      Find.find(artifacts_dir).select { |path| File.lstat(path).file? }
          .map { |path| path.delete_prefix("#{artifacts_dir}/") }.sort
    end

    private

    def copy_artifacts(id, artifacts_dir)
      self.class.files(artifacts_dir).each do |relative|
        dir = ensure_dir("results", id, "artifacts", *File.dirname(relative).split("/").reject { |part| part == "." })
        dest = File.join(dir, File.basename(relative))
        FileUtils.rm_f(dest) # リンクが置かれていても、その先に書かない
        FileUtils.copy_file(File.join(artifacts_dir, relative), dest)
      end
    end

    # 上から順に、リンクでないことを確かめながら作る。
    def ensure_dir(*parts)
      parts.inject(real_dir(@bridge_dir)) { |parent, part| real_dir(File.join(parent, part)) }
    end

    def real_dir(path)
      FileUtils.mkdir_p(path) unless File.symlink?(path)
      raise Unsafe, "not a real directory: #{path}" unless File.lstat(path).directory?

      path
    end
  end
end
