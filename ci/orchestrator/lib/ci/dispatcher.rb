# frozen_string_literal: true

require "logger"
require "time"

module CI
  # 要求ファイルを受け付け、Orchestrator に 1 件ずつ実行させ、結果を共有フォルダに返す。
  #
  # 動かすスレッドは 2 つ:
  #   本体   ジョブの実行（run_next）
  #   裏方   受付（scan）、health.json（heartbeat）、公開のやり直しと片付け（maintain）
  # 内部フォルダと共有フォルダの書き換えは @lock の中で行う。
  class Dispatcher
    # 終了の合図。StandardError にすると、途中の rescue で止まってしまう。
    class Stop < Exception; end # rubocop:disable Lint/InheritException

    POLL_SEC = 1
    SETTLE_SEC = 3
    HEALTH_SEC = 5
    RUNTIME_RETRY_SEC = 10
    MAINTAIN_SEC = 60
    MAX_QUEUE = 20
    KEEP_JOBS = 200
    MAX_AGE_SEC = 7 * 24 * 60 * 60

    CLEANUP_FAILURES = %w[cleanup_failed cleanup_incomplete].freeze
    PUBLISH_ERRORS = [Publisher::Unsafe, SystemCallError].freeze

    def initialize(orchestrator:, store:, publisher:, project_dir:, profiles:, default_profile: nil,
                   snapshot: SourceSnapshot.new, clock: SystemClock.new, logger: Logger.new($stderr))
      @orchestrator = orchestrator
      @store = store
      @publisher = publisher
      @project_dir = project_dir
      @profiles = profiles
      @default_profile = default_profile
      @snapshot = snapshot
      @clock = clock
      @logger = logger
      @lock = Mutex.new
      @stop_lock = Mutex.new
      @unsettled = {}
      @warned = {}
      @runtime_state = "unknown"
      @recovered = false
      @stopping = false
    end

    # 止められるまで動き続ける。
    def run
      @worker = Thread.current
      # Stop を受けるのは、ジョブの実行中（execute）だけにする。記録を書く途中では止めない。
      Thread.handle_interrupt(Stop => :never) do
        start
        background = Thread.new { background_loop }
        until @stopping
          run_next || @clock.sleep(POLL_SEC)
        end
      ensure
        # stop が印を付けてから raise するまでの間に抜けると、Stop が run の外に届いてしまう
        @stop_lock.synchronize { @stopping = true }
        background&.join
        shutdown
      end
    rescue Stop
      nil
    end

    # ほかのスレッドから呼ぶ。実行中のジョブを止め、後始末をして run を終わらせる。
    # 2 回目からは何もしない。後始末の途中で、もう一度止めないため。
    def stop
      @stop_lock.synchronize do
        next if @stopping

        @stopping = true
        @worker&.raise(Stop)
      end
    end

    # 前に途中で落ちたときの続きから始める。
    def start
      leftovers = recover_leftovers
      @store.running.each do |id|
        result = verdict(id, "interrupted", nil, "dispatcher_stopped", "the dispatcher stopped while this job was running")
        result["diagnostics"] += leftovers.fetch(id, [])
        finish(id, result)
      end
      @store.unpublished.each { |id| publish(id) }
      @publisher.capabilities(capabilities)
    end

    # 新しい要求を、置かれた順（更新時刻の順）に受け付ける。合図のファイルの更新も見る。
    def scan
      paths = new_request_paths
      @unsettled.keep_if { |key, _| key == :trigger || paths.include?(key) }
      paths.each { |path| receive(path) }
      receive_trigger
      @lock.synchronize { refresh_latest }
    end

    # 順番待ちの先頭を 1 件だけ実行し、その ID を返す。実行しなければ nil。
    def run_next
      id = @lock.synchronize { @store.queue.first }
      return if id.nil? || @stopping || !runtime_ready?

      Thread.handle_interrupt(Stop => :never) do
        @worker = Thread.current
        @lock.synchronize do
          @store.mark_running(id)
          publish_state(id, "running")
          refresh_latest
        end
        result = execute(id)
        # 後始末が済んでいなければ、次のジョブの前に片付け直す
        @recovered = false if result["diagnostics"].any? { |d| CLEANUP_FAILURES.include?(d["kind"]) }
        finish(id, result)
      end
      id
    end

    def heartbeat
      @lock.synchronize do
        @publisher.health("updated_at" => Time.now.iso8601, "runtime" => @runtime_state,
                          "running" => @store.running.first, "queued" => @store.queue.size)
      end
    end

    # 失敗した公開をやり直し、古いジョブを片付ける。
    def maintain
      @lock.synchronize { @store.unpublished }.each { |id| publish(id) }
      @lock.synchronize do
        @store.expired(keep: KEEP_JOBS, max_age_sec: MAX_AGE_SEC).each do |id|
          # 要求ファイルが残ったまま記録を消すと、新しい要求と取り違えて、もう一度実行してしまう。
          @store.delete(id) if @publisher.remove(id)
        end
      end
    end

    private

    def background_loop
      due = { heartbeat: HEALTH_SEC, maintain: MAINTAIN_SEC }.transform_values { |interval| [interval, -Float::INFINITY] }
      until @stopping
        guard(:scan)
        due.each do |name, (interval, last)|
          next if @clock.now - last < interval

          due[name] = [interval, @clock.now]
          guard(name)
        end
        @clock.sleep(POLL_SEC)
      end
    end

    # 裏方の失敗で、Dispatcher を止めない。
    def guard(name)
      send(name)
      @warned.delete(name)
    rescue StandardError => e
      warn_once(name, "#{name} failed: #{e.class}: #{e.message}")
    end

    def shutdown
      recover_leftovers if @interrupted # 止める途中で後始末が抜けた場合に備える
      @publisher.clear_health
    rescue *PUBLISH_ERRORS => e
      @logger.warn("could not remove health.json: #{e.message}")
    end

    # ---- 受付

    def new_request_paths
      dir = @publisher.requests_dir
      found = Dir.children(dir).grep(/\A[^.].*\.json\z/m).filter_map do |name|
        id = name.delete_suffix(".json")
        next warn_once(name, "ignored a request with an invalid name: #{name.inspect}") unless Orchestrator::JOB_ID.match?(id)
        next if @store.known?(id)

        path = File.join(dir, name)
        [File.lstat(path).mtime, path]
      rescue Errno::ENOENT
        nil
      end
      found.sort.map(&:last)
    end

    def receive(path)
      id = File.basename(path, ".json")
      submit(id, Request.read(path, profiles: @profiles))
    rescue Request::Unreadable => e
      @lock.synchronize { reject(id, nil, "request_invalid", e.message) } if settled?(path, file_signature(path))
    rescue Request::Invalid => e
      @lock.synchronize { reject(id, e.data, "request_invalid", e.message) }
    rescue Errno::ENOENT
      nil # 読む前に消えた
    end

    # 合図で始めるジョブは、同時に 1 つだけにする。実行中の更新は、終わってから最新の中身で 1 回だけ受け付ける。
    def receive_trigger
      signal = Trigger.read(@publisher.trigger_path)
      last = @store.trigger
      return if signal.nil? || signal.signature == last["signature"]
      return unless settled?(:trigger, signal.signature)
      return if @lock.synchronize { trigger_state(last["id"]) != :finalized }

      number, id = next_trigger_id(last["number"])
      begin
        submit(id, signal.request(id, profiles: @profiles, default_profile: @default_profile))
      rescue Request::Invalid => e
        @lock.synchronize { reject(id, e.data, "request_invalid", e.message) }
      end
      @store.record_trigger(number, id, signal.signature)
    end

    # まだ合図がないか、古い記録を片付けた後なら、終わったものとみなす。
    def trigger_state(id) = id && @store.known?(id) ? @store.state(id) : :finalized

    def next_trigger_id(number)
      loop do
        number += 1
        id = format("run-%06d", number)
        return [number, id] unless @store.known?(id)
      end
    end

    # @lock の中で呼ぶ。変わったときだけ書く。書けなくても続け、次の機会にやり直す。
    def refresh_latest
      last = @store.trigger
      id = last["id"]
      return unless id && @store.known?(id)

      state = @store.state(id)
      data = { "number" => last["number"], "status" => state == :finalized ? "finished" : state.to_s,
               "waiting" => trigger_waiting?(last), "dir" => "results/#{id}",
               "result" => (@store.result(id) if state == :finalized) }
      return if data == @latest

      @publisher.latest(data)
      @latest = data
      @warned.delete(:latest)
    rescue *PUBLISH_ERRORS => e
      warn_once(:latest, "could not write latest.json: #{e.message}")
    end

    # まだ受け付けていない合図があるか。
    def trigger_waiting?(last)
      signal = Trigger.read(@publisher.trigger_path)
      !signal.nil? && signal.signature != last["signature"]
    end

    def submit(id, request)
      @lock.synchronize do
        next reject(id, request.data, "queue_full", "more than #{MAX_QUEUE} jobs are waiting") if @store.queue.size >= MAX_QUEUE

        @store.accept(id, request.data)
        publish_state(id, "queued")
        @logger.info("#{id}: accepted")
      end
    end

    # SETTLE_SEC の間変わらなければ、書きかけではないとみなす。
    def settled?(key, signature)
      previous, since = @unsettled[key]
      return @clock.now - since >= SETTLE_SEC if previous == signature

      @unsettled[key] = [signature, @clock.now]
      false
    end

    def file_signature(path)
      stat = File.lstat(path)
      [stat.size, stat.mtime]
    rescue Errno::ENOENT
      nil
    end

    # @lock の中で呼ぶ。
    def reject(id, data, kind, message)
      result = verdict(id, "rejected", nil, kind, message)
      @store.reject(id, data, result.merge("request" => data, "source" => nil, "artifacts" => []))
      @logger.info("#{id}: rejected: #{message}")
      publish_locked(id)
    end

    # ---- 実行

    # 製品が止まっている間は、ジョブを失敗にせず待たせる。
    def runtime_ready?
      return false if @retry_at && @clock.now < @retry_at
      return recover_leftovers && @recovered unless @recovered

      @orchestrator.check
      runtime_ok
      true
    rescue Runtime::Error => e
      runtime_down(e)
      false
    end

    # 前に残ったコンテナを消し、ジョブごとの診断を返す。製品が止まっていれば、動き出してからやり直す。
    def recover_leftovers
      left = @orchestrator.recover.to_h { |result| [result["id"], result["diagnostics"]] }
      @recovered = true
      runtime_ok
      left
    rescue Runtime::Error => e
      runtime_down(e)
      {}
    end

    def runtime_ok
      @retry_at = nil
      @runtime_state = "ok"
      @warned.delete(:runtime)
    end

    def runtime_down(error)
      @retry_at = @clock.now + RUNTIME_RETRY_SEC
      @runtime_state = error.message[0, 300]
      warn_once(:runtime, "waiting for the runtime: #{error.message}")
    end

    def execute(id)
      source = nil
      result = Thread.handle_interrupt(Stop => :immediate) do
        copy = @snapshot.copy(@project_dir, @store.source_dir(id))
        source = copy.to_h.transform_keys(&:to_s)
        request = @store.request(id)
        @orchestrator.run("id" => id, "profile" => request["profile"], "paths" => request["scope"].fetch("paths", []),
                          "source_dir" => @store.source_dir(id), "artifacts_dir" => @store.artifacts_dir(id))
      end
      result.merge("source" => source)
    rescue Stop
      @interrupted = true
      verdict(id, "interrupted", nil, "dispatcher_stopped", "the dispatcher was stopped").merge("source" => source)
    rescue SourceSnapshot::Failed => e
      verdict(id, "completed", "error", "snapshot_failed", e.message)
    rescue StandardError => e
      @logger.error("#{id}: #{e.full_message(highlight: false)}")
      verdict(id, "completed", "error", "internal_error", e.message).merge("source" => source)
    end

    def verdict(id, status, outcome, kind, message)
      { "protocol_version" => 1, "id" => id, "status" => status, "outcome" => outcome, "exit_code" => nil,
        "duration_sec" => nil, "counts" => nil, "diagnostics" => [{ "kind" => kind, "message" => message }],
        "diagnostics_truncated" => false }
    end

    # 確定して、公開する。
    def finish(id, result)
      kept, omitted = Artifacts.select(@store.artifacts_dir(id))
      if omitted.any?
        note = { "kind" => "artifacts_omitted", "message" => "#{omitted.size} files: #{omitted.first(5).join(", ")[0, 300]}" }
        result = result.merge("diagnostics" => result["diagnostics"] + [note])
      end
      @lock.synchronize do
        @store.finalize(id, { "source" => nil }.merge(result, "request" => @store.request(id),
                                                              "artifacts" => kept.map { |path| "artifacts/#{path}" }))
        # 確定から公開までを続けて行う。latest.json が、写し終える前の成果物を指さないようにする。
        publish_locked(id)
        refresh_latest
      end
      @logger.info("#{id}: #{result["status"]} #{result["outcome"]}".rstrip)
    end

    # ---- 公開。失敗しても確定した結果は残るので、maintain と次の起動でやり直す。

    def publish(id) = @lock.synchronize { publish_locked(id) }

    def publish_locked(id)
      return unless @store.unpublished.include?(id)

      @publisher.publish(id, @store.result(id), @store.artifacts_dir(id))
      @store.mark_published(id)
    rescue *PUBLISH_ERRORS => e
      warn_once([:publish, id], "#{id}: could not publish: #{e.message}")
    end

    # state.json は目安なので、書けなくても続ける。
    def publish_state(id, status)
      @publisher.state(id, status)
    rescue *PUBLISH_ERRORS => e
      warn_once([:publish, id], "#{id}: could not publish: #{e.message}")
    end

    def capabilities
      { "protocol_version" => 1, "actions" => ["test"],
        "profiles" => @profiles.map do |name, profile|
          { "name" => name, "scopes" => profile.accepts_paths? ? %w[all files] : %w[all], "paths" => profile.test.paths }
        end,
        "limits" => { "max_queue" => MAX_QUEUE, "max_request_bytes" => Request::MAX_BYTES } }
    end

    # 毎秒の処理で、同じ警告を繰り返さない。
    def warn_once(key, message)
      @logger.warn(message) unless @warned[key] == message
      @warned[key] = message
      nil
    end
  end
end
