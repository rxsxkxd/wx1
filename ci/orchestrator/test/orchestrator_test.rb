# frozen_string_literal: true

require_relative "test_helper"

class OrchestratorTest < Minitest::Test
  Reply = CI::Runtime::Fake::Reply
  READY = ["pg_isready", "-h", "127.0.0.1", "-U", "postgres"].freeze
  FIXTURES = File.expand_path("fixtures", __dir__)

  def setup
    @clock = CI::FakeClock.new
    @artifacts = Dir.mktmpdir
    @runtime = CI::Runtime::Fake.new(images: ["sample-test:local", "postgres:16"], clock: @clock)
    @runtime.on_exec(READY) { Reply.new }
  end

  def teardown = FileUtils.remove_entry(@artifacts)

  def test_job_with_db_passes
    script_tests(examples: 3, failures: 0, exit_code: 0)
    result = run_job

    assert_equal ["completed", "passed", 0, []], result.values_at("status", "outcome", "exit_code", "diagnostics")
    assert_equal "connected\n", File.read("#{@artifacts}/stdout.log")
    assert_equal result, JSON.parse(JSON.generate(result)), "結果は JSON にできる値だけにする"
    assert_cleaned
  end

  def test_db_is_ready_before_tests_start
    attempts = 0
    @runtime.on_exec(READY) { Reply.new(exit_code: (attempts += 1) < 4 ? 2 : 0) }
    script_tests(examples: 1, failures: 0, exit_code: 0)

    assert_equal "passed", run_job["outcome"]
    starts = @runtime.events.each_index.select { |i| @runtime.events[i] == [:start, "test"] }
    last_ready = @runtime.events.rindex([:exec, "service-db", READY])
    assert_equal 4, attempts
    assert_operator last_ready, :<, starts.first
  end

  def test_failed_tests
    script_tests(examples: 3, failures: 1, exit_code: 1)
    result = run_job
    assert_equal ["completed", "failed", 1], result.values_at("status", "outcome", "exit_code")
    assert_cleaned
  end

  def test_timeout
    @runtime.on_exec(["run-tests"]) { Reply.new(duration_sec: 601) }
    result = run_job
    assert_equal ["timeout", nil], result.values_at("outcome", "exit_code")
    assert_cleaned
  end

  def test_service_never_ready
    @runtime.on_exec(READY) { Reply.new(exit_code: 2) }
    assert_error "service_not_ready", run_job
    refute_includes @runtime.events, [:start, "test"]
  end

  def test_missing_image
    @runtime = CI::Runtime::Fake.new(images: ["sample-test:local"], clock: @clock)
    assert_error "image_missing", run_job
  end

  def test_missing_report_is_not_success
    @runtime.on_exec(["run-tests"]) { Reply.new }
    assert_error "report_missing", run_job
  end

  def test_zero_tests_is_not_success
    script_tests(examples: 0, failures: 0, exit_code: 0)
    assert_error "no_tests", run_job
  end

  def test_profile_name_cannot_escape_directory
    assert_error "profile_invalid", run_job("profile" => "../profiles/with-db")
  end

  def test_duplicate_job_id_does_not_touch_running_job
    network = @runtime.create_network("job-001")
    running = @runtime.start(CI::Runtime::ContainerSpec.new(
                               job_id: "job-001", role: "test", image: "sample-test:local", command: nil,
                               env: {}, network:, cpus: 1, memory_mb: 256
                             ))
    assert_raises(ArgumentError) { run_job }
    assert_equal [running], @runtime.list("job-001")
  end

  private

  def run_job(overrides = {})
    CI::Orchestrator.new(runtime: @runtime, profiles_dir: "#{FIXTURES}/profiles", clock: @clock)
                    .run({ "id" => "job-001", "profile" => "with-db", "source_dir" => "#{FIXTURES}/source",
                           "artifacts_dir" => @artifacts }.merge(overrides))
  end

  # ソースが届き、DB の接続先に届くときだけテストが動く、という本物の条件をまねる。
  def script_tests(examples:, failures:, exit_code:)
    @runtime.on_exec(["run-tests"], role: "test") do |call|
      db = URI(call.env.fetch("DATABASE_URL")).host
      next Reply.new(exit_code: 99, stderr: "no source") unless call.files.key?("/src/app.txt")
      next Reply.new(exit_code: 98, stderr: "no db") unless call.runtime.reachable?(call.spec, db)

      call.files["/results/report.json"] =
        JSON.generate("summary" => { "example_count" => examples, "failure_count" => failures })
      Reply.new(exit_code:, stdout: "connected\n")
    end
  end

  def assert_error(kind, result)
    assert_equal ["completed", "error", kind],
                 [result["status"], result["outcome"], result["diagnostics"].first["kind"]]
    assert_cleaned
  end

  def assert_cleaned
    assert_empty @runtime.list
    assert_includes @runtime.events, [:cleanup, "job-001"]
  end
end
