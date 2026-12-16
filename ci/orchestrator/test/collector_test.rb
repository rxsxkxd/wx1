# frozen_string_literal: true

require_relative "test_helper"

class CollectorTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
    @report = "#{@dir}/report.json"
  end

  def teardown = FileUtils.remove_entry(@dir)

  def test_report_symlink_is_not_followed
    File.write("#{@dir}/outside.json", report)
    File.symlink("#{@dir}/outside.json", @report)
    assert_equal "passed", CI::Collector.judge(exec_result(0), "#{@dir}/outside.json").outcome
    assert_equal "error", CI::Collector.judge(exec_result(0), @report).outcome
  end

  def test_failure_has_the_line_that_failed
    backtrace = ["/usr/local/bundle/gems/rspec/lib/x.rb:9:in 'fail'", "/src/app/models/order.rb:7:in 'total'",
                 "/src/spec/order_spec.rb:42:in 'block'", "/src/spec/order_spec.rb:3:in 'top'"]
    verdict = judge(1, report(failures: 1, failed: [example(message: "\n\e[31mexpected: 1000\e[0m\n", backtrace:)]))
    assert_equal "failed", verdict.outcome
    assert_equal({ "examples" => 3, "failures" => 1, "pending" => 0 }, verdict.counts)
    assert_equal [{ "kind" => "test_failure", "test" => "Order total", "file" => "spec/order_spec.rb", "line" => 42,
                    "message" => "RuntimeError: expected: 1000" }], verdict.diagnostics
  end

  def test_falls_back_to_the_line_of_the_definition
    ["/src/other_spec/order_spec.rb:42:in 'x'", nil, "broken"].each do |entry|
      verdict = judge(1, report(failures: 1, failed: [example(backtrace: [entry])]))
      assert_equal 10, verdict.diagnostics.first["line"]
    end
  end

  def test_load_error_is_not_reported_as_no_tests
    data = JSON.parse(report(examples: 0)).merge("messages" => ["\nAn error occurred while loading ./spec/a_spec.rb.\n", "syntax error"])
    data["summary"]["errors_outside_of_examples_count"] = 1
    verdict = judge(1, JSON.generate(data))
    assert_equal "error", verdict.outcome
    assert_equal ["load_error", "An error occurred while loading ./spec/a_spec.rb.\nsyntax error"], verdict.diagnostics.first.values
    assert_equal "no_tests", judge(0, report(examples: 0)).diagnostics.first["kind"]
  end

  def test_unexpected_contents_do_not_raise
    ["[]", "{}", "null", "\xff", '{"summary": 1}', '{"summary": {"example_count": null, "failure_count": 0}}',
     '{"summary": {"example_count": "x", "failure_count": 0}}'].each do |content|
      assert_equal "report_broken", judge(0, content).diagnostics.first["kind"], content.inspect
    end
    odd = [1, { "status" => "failed" }, { "status" => "failed", "exception" => "x", "file_path" => ["a"] }]
    verdict = judge(1, report(failures: 2, failed: odd))
    assert_equal ["failed", 2], [verdict.outcome, verdict.diagnostics.size]
  end

  def test_limit_keeps_other_diagnostics
    failures = Array.new(21) { |i| { "kind" => "test_failure", "message" => "m#{i}" } }
    other = { "kind" => "cleanup_failed", "message" => "x" }
    assert_equal [failures.first(20) + [other], true], CI::Collector.limit(failures + [other])
    assert_equal [[other], false], CI::Collector.limit([other])
    long, truncated = CI::Collector.limit([other.merge("message" => "x" * 2001)])
    assert_equal [2000, true], [long.first["message"].size, truncated]
  end

  private

  def exec_result(code) = CI::Runtime::ExecResult.new(exit_code: code, timed_out: false, duration_sec: 1)

  def judge(code, content)
    File.binwrite(@report, content)
    CI::Collector.judge(exec_result(code), @report)
  end

  def report(examples: 3, failures: 0, failed: [])
    JSON.generate("summary" => { "example_count" => examples, "failure_count" => failures, "pending_count" => 0 },
                  "examples" => [{ "status" => "passed" }] + failed)
  end

  def example(backtrace:, message: "boom")
    { "status" => "failed", "full_description" => "Order total", "file_path" => "./spec/order_spec.rb", "line_number" => 10,
      "exception" => { "class" => "RuntimeError", "message" => message, "backtrace" => backtrace } }
  end
end
