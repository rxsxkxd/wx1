# frozen_string_literal: true

module OrchestratorHelper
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

  private

  def run_job(overrides = {})
    orchestrator.run({ "id" => "job-001", "profile" => "with-db", "source_dir" => "#{FIXTURES}/source",
                       "artifacts_dir" => @artifacts }.merge(overrides))
  end

  def orchestrator
    CI::Orchestrator.new(runtime: @runtime, profiles_dir: "#{FIXTURES}/profiles", clock: @clock)
  end

  def kinds(result) = result["diagnostics"].map { |d| d["kind"] }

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
    assert_equal ["completed", "error", kind], [result["status"], result["outcome"], kinds(result).first]
  end

  # コンテナもネットワークも残っていないこと。
  def assert_cleaned = assert_empty @runtime.jobs
end
