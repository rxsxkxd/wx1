# frozen_string_literal: true

require "fileutils"
require "json"
require "time"

module CI
  # 内部フォルダの記録。ジョブの状態は、ここにあるファイルだけで決まる。
  #   result.json がある → 確定済み / running だけある → 実行中 / どちらもない → 順番待ち
  #   published がある → 確定した結果を、共有フォルダに写し終えた
  class JobStore
    def initialize(dir)
      @dir = File.join(dir, "jobs")
      @trash = File.join(dir, "trash")
      @trigger = File.join(dir, "trigger.json")
      FileUtils.mkdir_p(@dir)
    end

    # request.json を最後に書く。書き終わるまでは、受け付けたことにならない。
    def known?(id) = File.exist?(path(id, "request.json"))

    def accept(id, data)
      start_over(id)
      record_request(id, data)
    end

    # 断った要求。結果を先に書くので、途中で落ちても順番待ちには見えない。
    def reject(id, data, result)
      start_over(id)
      AtomicFile.write_json(path(id, "result.json"), result)
      record_request(id, data)
    end

    # 最後に受け付けた合図。number は ID の連番、signature は Trigger#signature。
    def trigger
      JSON.parse(File.read(@trigger))
    rescue Errno::ENOENT
      { "number" => 0, "id" => nil, "signature" => nil }
    end

    def record_trigger(number, id, signature)
      AtomicFile.write_json(@trigger, { "number" => number, "id" => id, "signature" => signature })
    end

    # 順番待ちの ID を、受け付けた順に返す。
    def queue = ids_in(:queued).sort_by { |id| record(id)["sequence"] }

    def running = ids_in(:running)

    def unpublished = ids_in(:finalized).reject { |id| File.exist?(path(id, "published")) }

    def state(id)
      if File.exist?(path(id, "result.json")) then :finalized
      elsif File.exist?(path(id, "running")) then :running
      else :queued
      end
    end

    def request(id) = record(id)["request"]

    def mark_running(id) = FileUtils.touch(path(id, "running"))

    def mark_published(id) = FileUtils.touch(path(id, "published"))

    # 確定した結果は変えない。
    def finalize(id, result)
      raise ArgumentError, "already finalized: #{id}" if state(id) == :finalized

      AtomicFile.write_json(path(id, "result.json"), result)
      FileUtils.rm_rf(source_dir(id))
    end

    def result(id) = JSON.parse(File.read(path(id, "result.json")))

    # 確定から max_age_sec たったものと、新しい順に keep 件を超えたもの。
    def expired(keep:, max_age_sec:)
      newest_first = ids_in(:finalized).map { |id| [File.mtime(path(id, "result.json")), id] }.sort.reverse
      limit = Time.now - max_age_sec
      newest_first.each_with_index.select { |(time, _), index| index >= keep || time < limit }.map { |(_, id), _| id }
    end

    # 先に改名する。1 つずつ消す途中で落ちると、result.json だけが消えて順番待ちに見えてしまう。
    def delete(id)
      FileUtils.rm_rf(@trash)
      File.rename(path(id), @trash)
      FileUtils.rm_rf(@trash)
    end

    def source_dir(id) = path(id, "source")

    def artifacts_dir(id) = path(id, "artifacts")

    private

    def path(*parts) = File.join(@dir, *parts)

    def ids = Dir.children(@dir).select { |id| known?(id) }

    def ids_in(state) = ids.select { |id| state(id) == state }

    def start_over(id)
      FileUtils.rm_rf(path(id))
      FileUtils.mkdir_p(path(id))
    end

    def record_request(id, data)
      AtomicFile.write_json(path(id, "request.json"),
                            { "sequence" => next_sequence, "accepted_at" => Time.now.iso8601, "request" => data })
    end

    def record(id) = JSON.parse(File.read(path(id, "request.json")))

    def next_sequence = (ids.map { |id| record(id)["sequence"] }.max || 0) + 1
  end
end
