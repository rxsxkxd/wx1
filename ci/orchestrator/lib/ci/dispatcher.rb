# frozen_string_literal: true

require "logger"

module CI
  # 要求ファイルを受け付け、Orchestrator に 1 件ずつ実行させ、結果を共有フォルダに返す。
  # 今は 1 回分の処理（tick）の骨組みだけ。起動・復旧・終了・health.json は段階 5b で足す。
  class Dispatcher
    def initialize(orchestrator:, store:, publisher:, project_dir:, snapshot: SourceSnapshot.new, logger: Logger.new($stderr))
      @orchestrator = orchestrator
      @store = store
      @publisher = publisher
      @project_dir = project_dir
      @snapshot = snapshot
      @logger = logger
    end

    # 新しい要求を受け付け、順番待ちの先頭を 1 件だけ実行する。実行したジョブの ID を返す。
    def tick
      scan
      run_next
    end

    # 置かれた順（更新時刻の順）に受け付ける。
    def scan
      new_request_paths.each do |path|
        request = Request.read(path)
        @store.accept(request)
        @publisher.state(request.id, "queued")
      rescue Request::Invalid => e
        @logger.warn("ignored #{File.basename(path)}: #{e.message}") # 段階 5b で rejected にする
      end
    end

    def run_next
      id = @store.queue.first or return
      @store.mark_running(id)
      @publisher.state(id, "running")
      @store.finalize(id, execute(id))
      @publisher.publish(id, @store.result(id), @store.artifacts_dir(id))
      id
    end

    private

    def new_request_paths
      Dir.glob(File.join(@publisher.requests_dir, "*.json"))
         .reject { |path| @store.known?(File.basename(path, ".json")) }
         .sort_by { |path| [File.lstat(path).mtime, path] }
    end

    def execute(id)
      request = @store.request(id)
      fingerprint = @snapshot.copy(@project_dir, @store.source_dir(id))
      result = @orchestrator.run("id" => id, "profile" => request["profile"],
                                 "source_dir" => @store.source_dir(id), "artifacts_dir" => @store.artifacts_dir(id))
      result.merge("request" => request, "source" => { "fingerprint" => fingerprint },
                   "artifacts" => Publisher.files(@store.artifacts_dir(id)).map { |path| "artifacts/#{path}" })
    end
  end
end
