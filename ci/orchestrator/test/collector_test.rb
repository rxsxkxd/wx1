# frozen_string_literal: true

require_relative "test_helper"

class CollectorTest < Minitest::Test
  def test_report_symlink_is_not_followed
    Dir.mktmpdir do |dir|
      File.write("#{dir}/outside.json", '{"summary": {"example_count": 1, "failure_count": 0}}')
      File.symlink("#{dir}/outside.json", "#{dir}/report.json")
      passed = CI::Runtime::ExecResult.new(exit_code: 0, timed_out: false, duration_sec: 1)
      assert_equal "passed", CI::Collector.judge(passed, "#{dir}/outside.json").outcome
      assert_equal "error", CI::Collector.judge(passed, "#{dir}/report.json").outcome
    end
  end
end
