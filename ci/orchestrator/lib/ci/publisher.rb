# frozen_string_literal: true

require "fileutils"

module CI
  # 共有フォルダへの書き込み。共有フォルダは Agent も書けるので、途中のフォルダがリンクなら書かない。
  class Publisher
    class Unsafe < StandardError; end

    def initialize(bridge_dir)
      @bridge_dir = bridge_dir
    end

    # 呼ぶたびに、リンクに差し替えられていないかを確かめる。
    def requests_dir = ensure_dir("requests")

    # Agent が更新する、合図のファイル
    def trigger_path = File.join(ensure_dir, "run.json")

    # 合図で始めたジョブの、最新の状態と結果
    def latest(data) = AtomicFile.write_json(File.join(ensure_dir, "latest.json"), data)

    def capabilities(data) = AtomicFile.write_json(File.join(ensure_dir, "capabilities.json"), data)

    def health(data) = AtomicFile.write_json(File.join(ensure_dir, "health.json"), data)

    def clear_health = FileUtils.rm_f(File.join(ensure_dir, "health.json"))

    def state(id, status)
      AtomicFile.write_json(File.join(ensure_dir("results", id), "state.json"), { "id" => id, "status" => status })
    end

    # result.json を最後に書く。Agent は、これがあることだけを終わった印に使う。
    def publish(id, result, artifacts_dir)
      dir = ensure_dir("results", id)
      result["artifacts"].each { |path| copy_artifact(id, path.delete_prefix("artifacts/"), artifacts_dir) }
      AtomicFile.write_json(File.join(dir, "result.json"), result)
      state(id, result["status"])
    end

    # 要求ファイル、結果の順に消す。要求ファイルが残っていれば false。
    def remove(id)
      request = File.join(requests_dir, "#{id}.json")
      FileUtils.rm_rf(request)
      return false if File.exist?(request) || File.symlink?(request)

      FileUtils.rm_rf(File.join(ensure_dir("results"), id))
      true
    end

    private

    def copy_artifact(id, relative, artifacts_dir)
      dir = ensure_dir("results", id, "artifacts", *File.dirname(relative).split("/").reject { |part| part == "." })
      dest = File.join(dir, File.basename(relative))
      FileUtils.rm_f(dest)
      File.open(File.join(artifacts_dir, relative), File::RDONLY | File::NOFOLLOW) do |input|
        File.open(dest, File::WRONLY | File::CREAT | File::EXCL | File::BINARY) { |output| IO.copy_stream(input, output) }
      end
    end

    # 上から順に、リンクでないことを確かめながら作る。
    def ensure_dir(*parts)
      parts.inject(real_dir(@bridge_dir)) { |parent, part| real_dir(File.join(parent, part)) }
    end

    def real_dir(path)
      FileUtils.mkdir_p(path) unless File.symlink?(path) || File.exist?(path)
      raise Unsafe, "not a real directory: #{path}" unless File.lstat(path).directory?

      path
    end
  end
end
