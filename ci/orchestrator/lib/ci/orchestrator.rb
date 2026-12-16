# frozen_string_literal: true

require "fileutils"

module CI
  # 1 つのジョブを、サービスの起動からテスト・回収・後始末まで進める。
  # 受け取る job も返す結果も、JSON にできる値だけの Hash にする（設計書の「別マシンでの実行に備えて守ること」）。
  class Orchestrator
    class ServiceNotReady < StandardError; end

    JOB_ID = /\A[a-z0-9][a-z0-9_-]{0,39}\z/
    SOURCE_DIR = "/src"
    RESULTS_DIR = "/results"
    IDLE_COMMAND = %w[sleep infinity].freeze
    READY_INTERVAL_SEC = 1
    SHORT_TIMEOUT_SEC = 10

    def initialize(runtime:, profiles_dir:, clock: SystemClock.new)
      @runtime = runtime
      @profiles_dir = profiles_dir
      @clock = clock
    end

    # 製品が使えなければ Runtime::Error。
    def check = @runtime.check

    # job: "id" / "profile" / "source_dir" / "artifacts_dir" / "paths"（省くと、すべてのテスト）
    def run(job)
      id, profile_name, source_dir, artifacts_dir = job.fetch_values("id", "profile", "source_dir", "artifacts_dir")
      raise ArgumentError, "invalid job id: #{id.inspect}" unless JOB_ID.match?(id)
      # 前のレポートが残っていると、回収に失敗したときに古い結果で判定してしまう。
      raise ArgumentError, "artifacts_dir is not empty: #{artifacts_dir}" if Dir.exist?(artifacts_dir) && !Dir.empty?(artifacts_dir)

      started = @clock.now
      begin
        @runtime.check
        # 後始末は ID 単位なので、動いているジョブと同じ ID を受けると、そのコンテナまで消してしまう。
        raise ArgumentError, "job already exists: #{id}" if @runtime.jobs.include?(id)
      rescue Runtime::Error => e
        # まだ何も作っておらず、ID の重複も確かめられていないので、後始末はしない。
        return completed(id, Collector.error(kind_of_error(e), e.message), started:)
      end

      outcome = nil
      cleanup_diagnostics = []
      begin
        outcome = attempt(id, profile_name, job.fetch("paths", []), source_dir, artifacts_dir)
      ensure
        cleanup_diagnostics = clean(id) # 割り込み（Interrupt など）で抜けるときも消す
      end
      verdict, exit_code = outcome
      completed(id, verdict, started:, exit_code:, extra: cleanup_diagnostics)
    end

    # 前の Orchestrator が途中で落ちて残ったジョブを片付け、interrupted の結果を返す。
    # 残っているものをすべて消すので、ほかの Orchestrator が動いていない、起動のときだけ呼ぶ。
    # 結果が確定済みのジョブも含まれうる。確定済みの結果を上書きしないのは、呼び出し側の責任。
    def recover
      @runtime.check
      @runtime.jobs.map do |id|
        left = { "kind" => "orchestrator_stopped", "message" => "the previous orchestrator stopped before cleanup" }
        result(id, status: "interrupted", outcome: nil, exit_code: nil, duration_sec: nil,
                   diagnostics: [left] + clean(id))
      end
    end

    private

    # 結果と終了コードを返す。想定した失敗も、想定外の例外も、error の結果にする。
    def attempt(id, profile_name, paths, source_dir, artifacts_dir)
      profile = Profile.load(@profiles_dir, profile_name)
      command = profile.test_command(paths)
      FileUtils.mkdir_p(artifacts_dir)
      network = @runtime.create_network(id)
      addresses = profile.services.to_h { |service| [service.name, start_service(id, network, service)] }
      test = start_test(id, network, profile.test, source_dir)
      exec_result = run_test(test, command, profile, addresses, artifacts_dir)
      copy_diagnostics = collect(test, artifacts_dir)
      verdict = Collector.judge(exec_result, File.join(artifacts_dir, profile.test.report))
      [verdict.with(diagnostics: verdict.diagnostics + copy_diagnostics), exec_result.exit_code]
    rescue StandardError => e
      [Collector.error(kind_of_error(e), e.message), nil]
    end

    def completed(id, verdict, started:, exit_code: nil, extra: [])
      result(id, status: "completed", outcome: verdict.outcome, exit_code:,
                 duration_sec: (@clock.now - started).round(1), diagnostics: verdict.diagnostics + extra, counts: verdict.counts)
    end

    def result(id, status:, outcome:, exit_code:, duration_sec:, diagnostics:, counts: nil)
      diagnostics, truncated = Collector.limit(diagnostics)
      { "protocol_version" => 1, "id" => id, "status" => status, "outcome" => outcome,
        "exit_code" => exit_code, "duration_sec" => duration_sec, "counts" => counts,
        "diagnostics" => diagnostics, "diagnostics_truncated" => truncated }
    end

    def start_service(id, network, service)
      handle = @runtime.start(
        Runtime::ContainerSpec.new(job_id: id, role: "service-#{service.name}", image: service.image,
                                   command: service.command, env: service.env, network:,
                                   cpus: service.cpus, memory_mb: service.memory_mb)
      )
      wait_ready(handle, service)
      @runtime.address(handle)
    end

    def wait_ready(handle, service)
      deadline = @clock.now + service.ready_timeout_sec
      until @runtime.exec(handle, service.ready_command, timeout: SHORT_TIMEOUT_SEC).success?
        raise ServiceNotReady, "#{service.name} was not ready in #{service.ready_timeout_sec}s" if @clock.now >= deadline

        @clock.sleep(READY_INTERVAL_SEC)
      end
    end

    def start_test(id, network, test, source_dir)
      handle = @runtime.start(
        Runtime::ContainerSpec.new(job_id: id, role: "test", image: test.image, command: IDLE_COMMAND, env: {},
                                   network:, cpus: test.cpus, memory_mb: test.memory_mb)
      )
      made = @runtime.exec(handle, ["mkdir", "-p", SOURCE_DIR, RESULTS_DIR], timeout: SHORT_TIMEOUT_SEC)
      raise Runtime::StartFailed, "could not create #{SOURCE_DIR} and #{RESULTS_DIR}" unless made.success?

      @runtime.copy_in(handle, source_dir, SOURCE_DIR)
      handle
    end

    def run_test(handle, command, profile, addresses, artifacts_dir)
      File.open(File.join(artifacts_dir, "stdout.log"), "w") do |out|
        File.open(File.join(artifacts_dir, "stderr.log"), "w") do |err|
          @runtime.exec(handle, command, env: profile.test_env(addresses), workdir: SOURCE_DIR,
                                                      timeout: profile.timeout_sec, stdout: out, stderr: err)
        end
      end
    end

    # 回収に失敗しても、テストの終了コードや時間切れは失わない。レポートがなければ、判定で error になる。
    def collect(handle, artifacts_dir)
      @runtime.copy_out(handle, RESULTS_DIR, artifacts_dir)
      []
    rescue Runtime::Error => e
      [{ "kind" => kind_of_error(e), "message" => e.message }]
    end

    # 後始末の失敗は、テストの結果を変えずに診断へ残す。残ったものは、次の起動の recover で消す。
    def clean(id)
      left = @runtime.cleanup(id)
      left.empty? ? [] : [{ "kind" => "cleanup_incomplete", "message" => left.join(", ") }]
    rescue StandardError => e
      [{ "kind" => "cleanup_failed", "message" => e.message }]
    end

    def kind_of_error(error)
      case error
      when Profile::Invalid then "profile_invalid"
      when ServiceNotReady then "service_not_ready"
      when Runtime::ImageMissing then "image_missing"
      when Runtime::StartFailed then "start_failed"
      when Runtime::CopyFailed then "copy_failed"
      when Runtime::Unavailable then "runtime_unavailable"
      when Runtime::Error then "runtime_error"
      else "internal_error"
      end
    end
  end
end
