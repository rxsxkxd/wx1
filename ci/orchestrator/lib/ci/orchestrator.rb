# frozen_string_literal: true

require "fileutils"

module CI
  # 1 つのジョブを、サービスの起動からテスト・回収・後始末まで進める。
  # 受け取る job も返す結果も、JSON にできる値だけの Hash にする（設計書の「別マシンでの実行に備えて守ること」）。
  class Orchestrator
    class ServiceNotReady < StandardError; end

    JOB_ID = /\A[a-z0-9][a-z0-9_-]{0,62}\z/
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

    # job: "id" / "profile" / "source_dir" / "artifacts_dir"
    def run(job)
      id = job.fetch("id")
      raise ArgumentError, "invalid job id: #{id.inspect}" unless JOB_ID.match?(id)
      # 後始末は ID 単位なので、動いているジョブと同じ ID を受けると、そのコンテナまで消してしまう。
      raise ArgumentError, "job already exists: #{id}" if @runtime.list(id).any?

      started = @clock.now
      exec_result = nil
      verdict =
        begin
          profile = Profile.load(@profiles_dir, job.fetch("profile"))
          FileUtils.mkdir_p(job.fetch("artifacts_dir"))
          exec_result = execute(id, profile, job)
          Collector.judge(exec_result, File.join(job["artifacts_dir"], profile.test.report))
        rescue Profile::Invalid, ServiceNotReady, Runtime::Error => e
          Collector.error(kind_of_error(e), e.message)
        end
      diagnostics = verdict.diagnostics + clean(id)

      { "protocol_version" => 1, "id" => id, "status" => "completed", "outcome" => verdict.outcome,
        "exit_code" => exec_result&.exit_code, "duration_sec" => (@clock.now - started).round(1),
        "diagnostics" => diagnostics }
    end

    private

    def execute(id, profile, job)
      @runtime.check
      network = @runtime.create_network(id)
      addresses = profile.services.to_h { |service| [service.name, start_service(id, network, service)] }
      test = start_test(id, network, profile.test, job.fetch("source_dir"))
      run_test(test, profile, addresses, job.fetch("artifacts_dir"))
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

    def run_test(handle, profile, addresses, artifacts_dir)
      result = File.open(File.join(artifacts_dir, "stdout.log"), "w") do |out|
        File.open(File.join(artifacts_dir, "stderr.log"), "w") do |err|
          @runtime.exec(handle, profile.test.command, env: profile.test_env(addresses), workdir: SOURCE_DIR,
                                                      timeout: profile.timeout_sec, stdout: out, stderr: err)
        end
      end
      @runtime.copy_out(handle, RESULTS_DIR, artifacts_dir)
      result
    end

    # 後始末の失敗は、テストの結果を変えずに診断へ残す。
    def clean(id)
      left = @runtime.cleanup(id)
      left.empty? ? [] : [{ "kind" => "cleanup_incomplete", "message" => left.join(", ") }]
    rescue Runtime::Error => e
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
      else "runtime_error"
      end
    end
  end
end
