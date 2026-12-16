# frozen_string_literal: true

require "json"

module CI
  # 終了コードとレポートから outcome と診断を決める。今は RSpec の JSON 形式だけに対応する。
  # レポートはテストコードが作るので、形・大きさ・内容を信用しない。
  module Collector
    # counts はレポートが読めたときだけ入る。
    Verdict = Data.define(:outcome, :diagnostics, :counts) do
      def initialize(outcome:, diagnostics: [], counts: nil) = super
    end

    MAX_REPORT_BYTES = 20 * 1024 * 1024
    MAX_FAILURES = 20
    MAX_MESSAGE = 2_000
    ANSI_COLOR = /\e\[[0-9;]*m/

    module_function

    def judge(exec_result, report_path)
      return error("timeout", "test command timed out", outcome: "timeout") if exec_result.timed_out
      return error("report_missing", "report not found") unless File.file?(report_path)
      # リンクをたどると、ホストの別のファイルを読まされる。
      return error("report_broken", "report is a symbolic link") if File.symlink?(report_path)
      return error("report_broken", "report is larger than #{MAX_REPORT_BYTES} bytes") if File.size(report_path) > MAX_REPORT_BYTES

      judge_report(exec_result.exit_code, JSON.parse(File.read(report_path, encoding: Encoding::UTF_8)))
    rescue JSON::ParserError, EncodingError, ArgumentError, KeyError, TypeError, NoMethodError => e
      error("report_broken", e.message)
    end

    def judge_report(exit_code, report)
      summary = report.fetch("summary")
      examples, failed = summary.fetch_values("example_count", "failure_count").map { |n| Integer(n) }
      outside = Integer(summary.fetch("errors_outside_of_examples_count", 0))
      counts = { "examples" => examples, "failures" => failed, "pending" => Integer(summary.fetch("pending_count", 0)) }
      failures = failures_in(report)

      # 構文エラーなどで読み込めなかった。このとき RSpec は、1 件も実行せずに終わる。
      if outside.positive? then error("load_error", load_messages(report), counts:, others: failures)
      elsif examples.zero? then error("no_tests", "no tests were executed", counts:)
      elsif exit_code.zero? && failed.zero? then Verdict.new(outcome: "passed", counts:)
      elsif !exit_code.zero? && failed.positive? then Verdict.new(outcome: "failed", diagnostics: failures, counts:)
      else error("inconsistent", "exit code #{exit_code} but #{failed} failures in report", counts:, others: failures)
      end
    end

    def error(kind, message, outcome: "error", counts: nil, others: [])
      Verdict.new(outcome:, diagnostics: [{ "kind" => kind, "message" => message }] + others, counts:)
    end

    # 結果に載せる量に切り詰める。[診断, 切り詰めたか] を返す。失敗したテスト以外の診断は、件数を減らさない。
    def limit(diagnostics)
      failures, others = diagnostics.partition { |d| d["kind"] == "test_failure" }
      kept = failures.first(MAX_FAILURES) + others
      cut = kept.map { |d| d.merge("message" => d["message"][0, MAX_MESSAGE]) }
      [cut, failures.size > MAX_FAILURES || cut != kept]
    end

    def failures_in(report)
      Array(report["examples"]).select { |e| e.is_a?(Hash) && e["status"] == "failed" }.map do |example|
        file = text(example["file_path"]).delete_prefix("./")
        exception = example["exception"].is_a?(Hash) ? example["exception"] : {}
        { "kind" => "test_failure", "test" => text(example["full_description"])[0, 300], "file" => file[0, 300],
          "line" => failed_line(file, exception["backtrace"]) || example["line_number"],
          "message" => [exception["class"], exception["message"]].map { |v| text(v).strip }.reject(&:empty?).join(": ") }
      end
    end

    # テストのファイルの中で、実際に失敗した行。分からなければ nil（テストの定義の行を使う）。
    def failed_line(file, backtrace)
      return if file.empty?

      Array(backtrace).each do |entry|
        path, line = text(entry).split(":", 3)
        return line.to_i if path && line.to_i.positive? && (path == file || path.end_with?("/#{file}"))
      end
      nil
    end

    def load_messages(report)
      found = Array(report["messages"]).map { |m| text(m).strip }.reject(&:empty?).join("\n")
      found.empty? ? "errors occurred outside of examples" : found
    end

    def text(value) = value.to_s.scrub.gsub(ANSI_COLOR, "")
  end
end
