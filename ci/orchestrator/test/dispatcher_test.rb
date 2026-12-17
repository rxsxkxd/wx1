# frozen_string_literal: true

require_relative "test_helper"
require_relative "orchestrator_helper"
require "timeout"

class DispatcherTest < Minitest::Test
  include OrchestratorHelper

  def setup
    super
    @root = Dir.mktmpdir
    @project = "#{@root}/project"
    @bridge = "#{@project}/.agent-bridge"
    @internal = "#{@root}/internal"
    FileUtils.mkdir_p(@project)
    File.write("#{@project}/app.txt", "source")
    FileUtils.mkdir_p("#{@bridge}/requests")
    @log = StringIO.new
    restart
    script_tests(examples: 3, failures: 0, exit_code: 0)
  end

  def teardown
    FileUtils.remove_entry(@root)
    super
  end

  def test_request_to_result
    put_request("job-001")
    assert_equal "job-001", tick

    result = read("results/job-001/result.json")
    assert_equal ["completed", "passed", 0], result.values_at("status", "outcome", "exit_code")
    assert_equal "with-db", result.dig("request", "profile")
    assert_match(/\Asha256:\h{64}\z/, result.dig("source", "fingerprint"))
    assert_equal %w[artifacts/report.json artifacts/stderr.log artifacts/stdout.log], result["artifacts"]
    assert_equal "connected\n", File.read("#{@bridge}/results/job-001/artifacts/stdout.log")
    assert_equal "completed", read("results/job-001/state.json")["status"]
    assert_equal result, @store.result("job-001"), "内部フォルダの記録と、公開した内容が同じ"
    refute Dir.exist?(@store.source_dir("job-001")), "ソースの写しは残さない"
    assert_cleaned
  end

  def test_three_requests_run_one_by_one_in_order
    order = []
    @runtime.on_exec(["run-tests"]) { |call| order << [call.spec.job_id, @runtime.jobs.size] && Reply.new }
    put_request("job-b", at: 1)
    put_request("job-c", at: 2)
    put_request("job-a", at: 3)

    @dispatcher.scan
    assert_equal %w[queued queued queued], %w[job-b job-c job-a].map { |id| read("results/#{id}/state.json")["status"] }
    assert_equal ["job-b", "job-c", "job-a", nil], Array.new(4) { tick }
    assert_equal [["job-b", 1], ["job-c", 1], ["job-a", 1]], order, "同時に動くのは 1 件だけ"
  end

  def test_finished_request_is_not_run_again
    put_request("job-001")
    tick
    before = read("results/job-001/result.json")
    put_request("job-001", { "profile" => "other" })
    assert_nil tick
    assert_equal before, read("results/job-001/result.json")
  end

  def test_runs_only_the_requested_files
    ran = []
    ["run-tests", "spec/a_spec.rb", "spec/models/b_spec.rb"].then do |command|
      @runtime.on_exec(command) do |call|
        ran << call.command
        call.files["/results/report.json"] = JSON.generate(
          "summary" => { "example_count" => 2, "failure_count" => 1 },
          "examples" => [{ "status" => "failed", "full_description" => "B fails", "file_path" => "./spec/models/b_spec.rb",
                           "line_number" => 3, "exception" => { "class" => "E", "message" => "boom", "backtrace" => nil } }]
        )
        Reply.new(exit_code: 1)
      end
    end
    put_request("job-001", { "scope" => { "type" => "files", "paths" => %w[spec/a_spec.rb spec/models/b_spec.rb] } })
    tick
    result = read("results/job-001/result.json")
    assert_equal 1, ran.size
    assert_equal ["failed", 2, 1, false], [result["outcome"], *result["counts"].values_at("examples", "failures"), result["diagnostics_truncated"]]
    assert_equal [{ "kind" => "test_failure", "test" => "B fails", "file" => "spec/models/b_spec.rb", "line" => 3, "message" => "E: boom" }],
                 result["diagnostics"]
  end

  # ---- 検査

  def test_half_written_request_is_accepted_when_completed
    path = "#{@bridge}/requests/job-001.json"
    File.write(path, '{"protocol_version": 1,')
    @dispatcher.scan
    @clock.sleep(2)
    File.write(path, '{"protocol_version": 1, "id":')
    @dispatcher.scan
    @clock.sleep(2)
    @dispatcher.scan
    refute @store.known?("job-001"), "変わり続けている間は待つ"
    put_request("job-001")
    assert_equal "job-001", tick
  end

  def test_request_broken_for_three_seconds_is_rejected
    File.write("#{@bridge}/requests/job-001.json", "{")
    @dispatcher.scan
    refute @store.known?("job-001")
    @clock.sleep(3)
    @dispatcher.scan
    assert_rejected "job-001", /not valid JSON/
  end

  def test_bad_requests_are_rejected_without_starting_containers
    all = { "type" => "all" }
    files = ->(*paths) { { "scope" => { "type" => "files", "paths" => paths } } }
    {
      { "id" => "other" } => /id must match/, { "protocol_version" => 2 } => /protocol_version/,
      { "action" => "shell" } => /action/, { "profile" => "nothing" } => /profile must be/, { "profile" => ["with-db"] } => /profile must be/,
      { "command" => "rm" } => /unknown fields: command/, { "scope" => nil } => /scope must be/,
      { "scope" => all.merge("paths" => []) } => /no other fields/, { "scope" => { "type" => "x" } } => /scope type/,
      files.call => /paths must have/, files.call("../a_spec.rb") => /not allowed/, files.call("a/../../b") => /not allowed/,
      files.call("/etc/hosts") => /not allowed/, files.call("--require=x") => /not allowed/, files.call(1) => /must be a string/,
      files.call("spec/a_spec.rb", "lib/a.rb") => /must match/, files.call("spec/a_spec.rb:3") => /must match/,
      files.call("spec/a_spec.rb").merge("profile" => "all-only") => /does not accept/
    }.each_with_index do |(overrides, message), index|
      put_request("bad-#{index}", overrides)
      assert_nil tick
      assert_rejected "bad-#{index}", message
    end
    assert_empty @runtime.events
  end

  def test_unusual_files_are_rejected_without_blocking
    File.write("#{@root}/secret.json", '{"token": "secret"}')
    File.symlink("#{@root}/secret.json", "#{@bridge}/requests/link.json")
    File.mkfifo("#{@bridge}/requests/fifo.json")
    FileUtils.mkdir_p("#{@bridge}/requests/dir.json")
    File.write("#{@bridge}/requests/big.json", " " * (64 * 1024 + 1))
    File.binwrite("#{@bridge}/requests/binary.json", "\xff\xfe")
    Timeout.timeout(5) { tick }
    %w[link fifo dir].each { |id| assert_rejected id, /regular file/ }
    assert_rejected "big", /larger than/
    refute_includes File.read("#{@bridge}/results/link/result.json"), "secret"
    @clock.sleep(3)
    tick
    assert_rejected "binary", /not valid JSON/
  end

  def test_invalid_names_are_ignored_and_logged_once
    ["JOB.json", "a b.json", "#{"a" * 41}.json", ".hidden.json", "note.txt"].each { |name| File.write("#{@bridge}/requests/#{name}", "{}") }
    3.times { tick }
    assert_empty Dir.children("#{@internal}/jobs")
    assert_equal 1, @log.string.scan("JOB.json").size
  end

  def test_requests_over_the_limit_are_rejected
    21.times { |i| put_request("job-#{format("%02d", i)}", at: i + 1) }
    @dispatcher.scan
    assert_equal 20, @store.queue.size
    assert_equal "queue_full", kinds(read("results/job-20/result.json")).first
  end

  # ---- 復旧

  def test_job_running_at_crash_is_interrupted_and_queue_continues
    put_request("job-001", at: 1)
    put_request("job-002", at: 2)
    @runtime.on_exec(["run-tests"]) { raise NoMemoryError } # rescue されずに落ちる
    assert_raises(NoMemoryError) { tick }
    @runtime.create_network("job-001") # 後始末もできなかった
    script_tests(examples: 3, failures: 0, exit_code: 0)

    restart
    @dispatcher.start
    result = read("results/job-001/result.json")
    assert_equal ["interrupted", nil], result.values_at("status", "outcome")
    assert_equal %w[dispatcher_stopped orchestrator_stopped], kinds(result)
    assert_cleaned
    assert_equal ["job-002", nil], [tick, tick]
    assert_equal "passed", read("results/job-002/result.json")["outcome"]
  end

  def test_result_finalized_before_crash_is_published_on_restart
    put_request("job-001")
    @publisher.define_singleton_method(:publish) { |*| raise NoMemoryError }
    assert_raises(NoMemoryError) { tick }
    refute File.exist?("#{@bridge}/results/job-001/result.json")

    restart
    @dispatcher.start
    assert_equal "passed", read("results/job-001/result.json")["outcome"]
    assert_equal "connected\n", File.read("#{@bridge}/results/job-001/artifacts/stdout.log")
    assert_nil tick
  end

  def test_leftover_container_does_not_overwrite_a_finalized_result
    @runtime.stick("test")
    put_request("job-001")
    tick
    before = read("results/job-001/result.json")
    assert_equal ["passed", ["cleanup_incomplete"]], [before["outcome"], kinds(before)]

    @runtime.recover!
    restart
    @dispatcher.start
    assert_equal before, read("results/job-001/result.json")
    assert_cleaned
  end

  def test_crash_while_rejecting_does_not_run_the_request
    # 記録を書く前に落ちた場合と、書いた直後に落ちた場合
    { "job-001" => false, "job-002" => true }.each do |id, write|
      put_request(id, { "action" => "shell" })
      @store.define_singleton_method(:record_request) do |*args|
        super(*args) if write
        raise NoMemoryError
      end
      assert_raises(NoMemoryError) { tick }
      restart
      @dispatcher.start
      assert_nil tick
      assert_rejected id, /action/
    end
  end

  # ---- 製品の停止

  def test_waits_until_the_runtime_is_available
    @runtime.fail_on(:check, CI::Runtime::Unavailable.new("docker is not running"))
    @dispatcher.start
    put_request("job-001")
    assert_nil tick
    @dispatcher.heartbeat
    assert_equal ["docker is not running", nil, 1], read("health.json").values_at("runtime", "running", "queued")
    assert_equal "queued", read("results/job-001/state.json")["status"]

    @runtime.recover!
    assert_nil tick, "10 秒たつまでは確かめ直さない"
    @clock.sleep(10)
    assert_equal "job-001", tick
    @dispatcher.heartbeat
    assert_equal ["ok", nil, 0], read("health.json").values_at("runtime", "running", "queued")
    assert_equal 1, @log.string.scan("waiting for the runtime").size
  end

  def test_leftovers_are_removed_before_the_next_job
    @dispatcher.start
    @runtime.on_exec(["run-tests"]) { @runtime.unresponsive! && Reply.new } # ジョブの途中で製品が止まる
    put_request("job-001")
    tick
    assert_includes kinds(read("results/job-001/result.json")), "cleanup_failed"
    @runtime.recover!
    assert_equal ["job-001"], @runtime.jobs

    script_tests(examples: 3, failures: 0, exit_code: 0)
    put_request("job-002")
    assert_equal "job-002", tick
    assert_equal "passed", read("results/job-002/result.json")["outcome"]
    assert_cleaned
  end

  # ---- 共有フォルダと成果物

  def test_link_placed_by_the_agent_is_not_followed_and_publishing_is_retried
    outside = "#{@root}/outside"
    FileUtils.mkdir_p(outside)
    FileUtils.mkdir_p("#{@bridge}/results")
    File.symlink(outside, "#{@bridge}/results/job-001")
    put_request("job-001", at: 1)
    put_request("job-002", at: 2)
    assert_equal %w[job-001 job-002], [tick, tick]
    assert_empty Dir.children(outside)
    assert_equal "passed", read("results/job-002/result.json")["outcome"]

    File.unlink("#{@bridge}/results/job-001")
    @dispatcher.maintain
    assert_equal "passed", read("results/job-001/result.json")["outcome"]
  end

  def test_links_and_large_files_are_not_published
    File.write("#{@root}/secret", "secret")
    secret = "#{@root}/secret"
    internal = @store.artifacts_dir("job-001")
    @runtime.define_singleton_method(:copy_out) do |handle, from, to|
      super(handle, from, to)
      File.symlink(secret, "#{internal}/link.txt")
      File.open("#{internal}/huge.bin", "w") { |f| f.truncate(21 * 1024 * 1024) }
    end
    put_request("job-001")
    tick
    result = read("results/job-001/result.json")
    assert_equal "passed", result["outcome"]
    assert_equal ["artifacts_omitted"], kinds(result)
    assert_equal %w[report.json stderr.log stdout.log], Dir.children("#{@bridge}/results/job-001/artifacts").sort
  end

  def test_unreadable_source_is_an_error_result
    FileUtils.chmod(0o000, "#{@project}/app.txt")
    put_request("job-001")
    tick
    assert_error "snapshot_failed", read("results/job-001/result.json")
  end

  # ---- 片付け

  def test_old_jobs_are_removed_and_not_run_again
    put_request("job-old")
    put_request("job-new")
    2.times { tick }
    age("job-old", 8)
    @dispatcher.maintain
    refute @store.known?("job-old")
    refute File.exist?("#{@bridge}/results/job-old")
    assert_equal "passed", read("results/job-new/result.json")["outcome"]
    assert_nil tick
  end

  def test_record_is_kept_while_the_request_file_remains
    put_request("job-001")
    tick
    age("job-001", 8)
    FileUtils.chmod(0o500, "#{@bridge}/requests")
    @dispatcher.maintain
    assert_nil tick, "記録を消すと、もう一度実行してしまう"
    assert @store.known?("job-001")
  ensure
    FileUtils.chmod(0o700, "#{@bridge}/requests")
  end

  # ---- 合図のファイル

  def test_touching_the_trigger_runs_all_tests
    signal("", at: 1)
    assert_nil tick, "更新が 3 秒止まるまで待つ"
    @clock.sleep(3)
    assert_equal "run-000001", tick
    latest = read("latest.json")
    assert_equal [1, "finished", false, "results/run-000001"], latest.values_at("number", "status", "waiting", "dir")
    assert_equal read("results/run-000001/result.json"), latest["result"]
    assert_equal({ "type" => "all" }, latest.dig("result", "request", "scope"))
    assert_nil settle_and_tick, "更新されなければ、もう一度は動かない"

    signal("", at: 2)
    assert_equal "run-000002", settle_and_tick
    assert_equal 2, read("latest.json")["number"]
  end

  def test_trigger_contents_choose_the_files
    commands = []
    @runtime.on_exec(["run-tests", "spec/a_spec.rb"]) { |call| commands << call.command && Reply.new }
    signal('{"scope": {"type": "files", "paths": ["spec/a_spec.rb"]}}')
    assert_equal "run-000001", settle_and_tick
    assert_equal 1, commands.size
  end

  def test_changes_during_a_run_become_one_more_run
    during = nil
    signal("", at: 1)
    @runtime.on_exec(["run-tests"]) do
      [2, 3, 4].each do |at|
        signal("", at:)
        settle_and_scan
      end
      during = read("latest.json")
      Reply.new
    end
    settle_and_tick
    assert_equal [1, "running", true, nil], during.values_at("number", "status", "waiting", "result")
    assert_equal [1, "finished", true], read("latest.json").values_at("number", "status", "waiting")
    assert_equal ["run-000002", nil], [settle_and_tick, settle_and_tick]
    assert_equal [2, "finished", false], read("latest.json").values_at("number", "status", "waiting")
  end

  def test_restart_does_not_repeat_but_notices_changes_made_while_stopped
    signal("", at: 1)
    settle_and_tick
    restart
    @dispatcher.start
    assert_nil settle_and_tick
    [2, 3].each { |at| signal("", at:) }
    restart
    @dispatcher.start
    assert_equal ["run-000002", nil], [settle_and_tick, settle_and_tick]
  end

  def test_bad_trigger_is_reported_in_latest
    File.write("#{@root}/secret.json", "secret-value")
    cases = { "{" => /not valid JSON/, "[]" => /must be an object/, '{"command": "rm"}' => /unknown fields/,
              '{"profile": "x"}' => /profile must be/, '{"scope": {"type": "files", "paths": ["../a"]}}' => /not allowed/ }
    cases.each_with_index do |(content, message), index|
      signal(content)
      assert_nil settle_and_tick
      latest = read("latest.json")
      assert_equal [index + 1, "finished", "rejected"], [latest["number"], latest["status"], latest["result"]["status"]]
      assert_match message, latest["result"]["diagnostics"].first["message"]
    end
    File.unlink("#{@bridge}/run.json")
    File.symlink("#{@root}/secret.json", "#{@bridge}/run.json")
    settle_and_tick
    assert_match(/regular file/, read("latest.json")["result"]["diagnostics"].first["message"])
    refute_includes File.read("#{@bridge}/latest.json"), "secret-value"
  end

  def test_trigger_number_skips_ids_already_used
    put_request("run-000001")
    tick
    signal("")
    assert_equal "run-000002", settle_and_tick
  end

  def test_number_continues_after_old_jobs_are_removed
    signal("", at: 1)
    settle_and_tick
    age("run-000001", 8)
    @dispatcher.maintain
    signal("", at: 2)
    assert_equal "run-000002", settle_and_tick
  end

  # ---- 起動から終了まで

  def test_stop_interrupts_the_running_job_and_keeps_the_queue
    started = Thread::Queue.new
    @runtime.on_exec(["run-tests"]) { started << true && Kernel.sleep }
    put_request("job-001", at: 1)
    put_request("job-002", at: 2)
    restart(clock: ShortClock.new)
    thread = Thread.new { @dispatcher.run }
    Timeout.timeout(5) { started.pop }
    Timeout.timeout(5) { Kernel.sleep 0.01 until File.exist?("#{@bridge}/health.json") }
    @dispatcher.stop
    @dispatcher.stop
    assert thread.join(5), "終わらない"

    result = read("results/job-001/result.json")
    assert_equal ["interrupted", nil, "verified"], [result["status"], result["outcome"], result.dig("source", "consistency")]
    assert_cleaned
    assert_equal ["job-002"], @store.queue
    refute File.exist?("#{@bridge}/health.json")
    assert_equal({ "with-db" => %w[all files], "all-only" => %w[all] },
                 read("capabilities.json")["profiles"].to_h { |p| p.values_at("name", "scopes") })
  end

  def test_second_stop_does_not_break_the_cleanup
    cleanups = 0
    dispatcher = nil
    @runtime.define_singleton_method(:cleanup) do |id|
      cleanups += 1
      dispatcher.stop
      super(id)
    end
    @runtime.on_exec(["run-tests"]) { dispatcher.stop }
    put_request("job-001")
    restart(clock: ShortClock.new)
    dispatcher = @dispatcher
    assert Thread.new { dispatcher.run }.join(5), "終わらない"
    assert_equal "interrupted", read("results/job-001/result.json")["status"]
    assert_equal 1, cleanups, "途中で止められていれば、終了のときにもう一度呼ばれる"
  end

  def test_requests_are_rejected_while_a_job_is_running
    release = Thread::Queue.new
    @runtime.on_exec(["run-tests"]) { release.pop && Reply.new }
    put_request("job-001")
    restart(clock: ShortClock.new)
    thread = Thread.new { @dispatcher.run }
    wait_for("results/job-001/state.json") { |state| state["status"] == "running" }
    put_request("bad", { "action" => "shell" })
    wait_for("results/bad/result.json") { |result| result["status"] == "rejected" }
    release << true
    wait_for("results/job-001/result.json") { |result| result["status"] == "completed" }
  ensure
    @dispatcher.stop
    assert thread.join(5), "終わらない"
  end

  # 時刻は本物のまま、待ち時間だけを短くする。
  class ShortClock < CI::SystemClock
    def sleep(_sec) = super(0.01)
  end

  private

  # 内部フォルダと共有フォルダだけを引き継いだ、新しい Dispatcher にする。
  def restart(clock: @clock)
    profile = CI::Profile.load("#{FIXTURES}/profiles", "with-db")
    data = YAML.safe_load_file("#{FIXTURES}/profiles/with-db.yml")
    data["test"].delete("paths")
    all_only = CI::Profile.new(data.merge("name" => "all-only"))
    @store = CI::JobStore.new(@internal)
    @publisher = CI::Publisher.new(@bridge)
    @dispatcher = CI::Dispatcher.new(orchestrator:, store: @store, publisher: @publisher, project_dir: @project,
                                     profiles: { "with-db" => profile, "all-only" => all_only }, default_profile: "with-db", clock:, logger: Logger.new(@log))
  end

  def tick
    @dispatcher.scan
    @dispatcher.run_next
  end

  def signal(content, at: nil)
    File.write("#{@bridge}/run.json", content)
    File.utime(at, at, "#{@bridge}/run.json") if at
  end

  def settle_and_scan
    @dispatcher.scan
    @clock.sleep(3.1) # 小数の誤差で 3 秒に届かないことがないように
    @dispatcher.scan
  end

  def settle_and_tick
    settle_and_scan
    @dispatcher.run_next
  end

  def wait_for(path)
    Timeout.timeout(5) { Kernel.sleep 0.01 until File.exist?("#{@bridge}/#{path}") && yield(read(path)) }
  end

  def age(id, days)
    time = Time.now - (days * 24 * 60 * 60)
    File.utime(time, time, "#{@internal}/jobs/#{id}/result.json")
  end

  def assert_rejected(id, message)
    result = read("results/#{id}/result.json")
    assert_equal ["rejected", nil], result.values_at("status", "outcome")
    assert_match message, result["diagnostics"].first["message"]
  end

  def put_request(id, overrides = {}, at: nil)
    path = "#{@bridge}/requests/#{id}.json"
    File.write(path, JSON.generate({ "protocol_version" => 1, "id" => id, "action" => "test", "profile" => "with-db",
                                     "scope" => { "type" => "all" } }.merge(overrides)))
    File.utime(at, at, path) if at
  end

  def read(path) = JSON.parse(File.read("#{@bridge}/#{path}"))
end
