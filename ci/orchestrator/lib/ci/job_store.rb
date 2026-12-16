# frozen_string_literal: true

require "fileutils"
require "json"
require "time"

module CI
  # 内部フォルダの記録。ジョブの状態は、ここにあるファイルだけで決まる。
  #   result.json がある → 確定済み / running だけある → 実行中 / どちらもない → 順番待ち
  class JobStore
    def initialize(dir)
      @dir = File.join(dir, "jobs")
      FileUtils.mkdir_p(@dir)
    end

    def known?(id) = File.exist?(path(id, "request.json"))

    def accept(request)
      FileUtils.mkdir_p(path(request.id))
      AtomicFile.write_json(path(request.id, "request.json"),
                            { "sequence" => next_sequence, "accepted_at" => Time.now.iso8601, "request" => request.data })
    end

    # 順番待ちの ID を、受け付けた順に返す。
    def queue = ids.select { |id| state(id) == :queued }.sort_by { |id| record(id)["sequence"] }

    def state(id)
      if File.exist?(path(id, "result.json")) then :finalized
      elsif File.exist?(path(id, "running")) then :running
      else :queued
      end
    end

    def request(id) = record(id)["request"]

    def mark_running(id) = FileUtils.touch(path(id, "running"))

    # 確定した結果は変えない。
    def finalize(id, result)
      raise ArgumentError, "already finalized: #{id}" if state(id) == :finalized

      AtomicFile.write_json(path(id, "result.json"), result)
      FileUtils.rm_rf(source_dir(id))
    end

    def result(id) = JSON.parse(File.read(path(id, "result.json")))

    def source_dir(id) = path(id, "source")

    def artifacts_dir(id) = path(id, "artifacts")

    private

    def path(*parts) = File.join(@dir, *parts)

    def ids = Dir.children(@dir).select { |id| known?(id) }

    def record(id) = JSON.parse(File.read(path(id, "request.json")))

    def next_sequence = (ids.map { |id| record(id)["sequence"] }.max || 0) + 1
  end
end
