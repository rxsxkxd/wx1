# frozen_string_literal: true

require "json"

module CI
  # 終了コードとレポートから outcome を決める。今は RSpec の JSON 形式だけに対応する。
  module Collector
    Verdict = Data.define(:outcome, :diagnostics)

    module_function

    def judge(exec_result, report_path)
      return error("timeout", "test command timed out", outcome: "timeout") if exec_result.timed_out
      return error("report_missing", "report not found") unless File.file?(report_path)
      # レポートはテストコードが作るので信用しない。リンクをたどると、ホストの別のファイルを読まされる。
      return error("report_broken", "report is a symbolic link") if File.symlink?(report_path)

      summary = JSON.parse(File.read(report_path)).fetch("summary")
      examples = summary.fetch("example_count")
      failures = summary.fetch("failure_count")

      if examples.zero? then error("no_tests", "no tests were executed")
      elsif exec_result.exit_code.zero? && failures.zero? then Verdict.new(outcome: "passed", diagnostics: [])
      elsif !exec_result.exit_code.zero? && failures.positive? then Verdict.new(outcome: "failed", diagnostics: [])
      else error("inconsistent", "exit code #{exec_result.exit_code} but #{failures} failures in report")
      end
    rescue JSON::ParserError, KeyError, TypeError, NoMethodError => e
      error("report_broken", e.message)
    end

    def error(kind, message, outcome: "error")
      Verdict.new(outcome:, diagnostics: [{ "kind" => kind, "message" => message }])
    end
  end
end
