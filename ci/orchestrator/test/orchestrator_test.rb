# frozen_string_literal: true

require_relative "test_helper"
require_relative "orchestrator_helper"

class OrchestratorTest < Minitest::Test
  include OrchestratorHelper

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
    assert_cleaned
    refute_includes @runtime.events, [:start, "test"]
  end

  def test_missing_image
    @runtime = CI::Runtime::Fake.new(images: ["sample-test:local"], clock: @clock)
    assert_error "image_missing", run_job
    assert_cleaned
  end

  def test_missing_report_is_not_success
    @runtime.on_exec(["run-tests"]) { Reply.new }
    assert_error "report_missing", run_job
    assert_cleaned
  end

  def test_zero_tests_is_not_success
    script_tests(examples: 0, failures: 0, exit_code: 0)
    assert_error "no_tests", run_job
    assert_cleaned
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
end
