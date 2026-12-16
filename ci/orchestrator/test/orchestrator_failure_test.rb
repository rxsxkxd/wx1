# frozen_string_literal: true

require_relative "test_helper"
require_relative "orchestrator_helper"

# 実物では起こしにくい失敗のシナリオ。設計書の「フェイク」の表に対応する。
class OrchestratorFailureTest < Minitest::Test
  include OrchestratorHelper

  Rt = CI::Runtime

  def test_unresponsive_from_the_start
    @runtime.unresponsive!
    result = run_job
    assert_error "runtime_unavailable", result
    assert_equal Rt::Fake::UNRESPONSIVE_SEC, result["duration_sec"], "1 回の制限時間であきらめる"
  end

  def test_becomes_unresponsive_during_tests
    @runtime.on_exec(["run-tests"]) { @runtime.unresponsive! && Reply.new }
    result = run_job
    assert_equal %w[runtime_unavailable cleanup_failed], kinds(result)
    assert_equal "error", result["outcome"]

    @runtime.recover!
    assert_equal ["job-001"], @runtime.jobs, "消せなかったものは、次の recover で見つかる"
    orchestrator.recover
    assert_cleaned
  end

  def test_service_left_half_created
    @runtime.fail_on(:start, Rt::StartFailed.new("boom"), role: "service-db", after: true)
    assert_error "start_failed", run_job
    assert_cleaned
  end

  def test_test_container_left_half_created
    @runtime.fail_on(:start, Rt::StartFailed.new("boom"), role: "test", after: true)
    assert_error "start_failed", run_job
    assert_cleaned
  end

  def test_network_left_half_created
    @runtime.fail_on(:create_network, Rt::StartFailed.new("boom"), after: true)
    assert_error "start_failed", run_job
    assert_cleaned
  end

  def test_source_copy_fails
    @runtime.fail_on(:copy_in, Rt::CopyFailed.new("denied"))
    assert_error "copy_failed", run_job
    assert_cleaned
  end

  def test_report_copy_failure_keeps_exit_code
    script_tests(examples: 3, failures: 1, exit_code: 1)
    @runtime.fail_on(:copy_out, Rt::CopyFailed.new("gone"))
    result = run_job
    assert_equal ["error", 1], result.values_at("outcome", "exit_code")
    assert_equal %w[report_missing copy_failed], kinds(result)
    assert_cleaned
  end

  def test_report_copy_failure_does_not_hide_timeout
    @runtime.on_exec(["run-tests"]) { Reply.new(duration_sec: 601) }
    @runtime.fail_on(:copy_out, Rt::CopyFailed.new("gone"))
    assert_equal "timeout", run_job["outcome"]
  end

  def test_old_report_is_never_judged
    File.write("#{@artifacts}/report.json", '{"summary": {"example_count": 3, "failure_count": 0}}')
    assert_raises(ArgumentError) { run_job }
    assert_empty @runtime.events
  end

  def test_broken_report_is_not_success
    @runtime.on_exec(["run-tests"]) do |call|
      call.files["/results/report.json"] = '{"summary": {"example_count": 3'
      Reply.new
    end
    assert_error "report_broken", run_job
  end

  def test_exit_code_and_report_disagree
    script_tests(examples: 3, failures: 0, exit_code: 1)
    assert_error "inconsistent", run_job
  end

  def test_incomplete_cleanup_does_not_change_the_outcome
    script_tests(examples: 3, failures: 0, exit_code: 0)
    @runtime.stick("service-db")
    result = run_job
    assert_equal "passed", result["outcome"]
    assert_equal %w[cleanup_incomplete], kinds(result)
    assert_includes result["diagnostics"].first["message"], "service-db"
  end

  def test_failed_cleanup_does_not_change_the_outcome
    script_tests(examples: 3, failures: 0, exit_code: 0)
    @runtime.fail_on(:cleanup, Rt::Unavailable.new("gone"))
    result = run_job
    assert_equal ["passed", %w[cleanup_failed]], [result["outcome"], kinds(result)]
  end

  def test_unexpected_exception_becomes_an_error_result
    @runtime.on_exec(["run-tests"]) { raise Errno::ENOSPC }
    assert_error "internal_error", run_job
    assert_cleaned
  end

  def test_interrupt_cleans_up_and_propagates
    @runtime.on_exec(["run-tests"]) { raise Interrupt }
    assert_raises(Interrupt) { run_job }
    assert_cleaned
  end

  def test_recover_after_crash
    leave_containers("job-a")
    @runtime.create_network("job-b") # コンテナを作る前に落ちたジョブ
    results = orchestrator.recover

    assert_equal %w[job-a job-b], results.map { |r| r["id"] }
    results.each do |r|
      assert_equal ["interrupted", nil, nil], r.values_at("status", "outcome", "exit_code")
      assert_equal r, JSON.parse(JSON.generate(r))
    end
    assert_empty @runtime.jobs
    assert_empty orchestrator.recover, "2 回目は何もしない"
  end

  def test_recover_continues_when_one_job_cannot_be_removed
    leave_containers("job-a", role: "service-db")
    leave_containers("job-b")
    @runtime.stick("service-db")
    results = orchestrator.recover
    assert_equal %w[orchestrator_stopped cleanup_incomplete], kinds(results[0])
    assert_equal %w[orchestrator_stopped], kinds(results[1])
    assert_equal ["job-a"], @runtime.jobs
  end

  def test_recover_raises_when_unresponsive
    @runtime.unresponsive!
    assert_raises(Rt::Unavailable) { orchestrator.recover }
  end

  private

  def leave_containers(job_id, role: "test")
    network = @runtime.create_network(job_id)
    @runtime.start(Rt::ContainerSpec.new(job_id:, role:, image: "sample-test:local", command: nil,
                                         env: {}, network:, cpus: 1, memory_mb: 256))
  end
end
