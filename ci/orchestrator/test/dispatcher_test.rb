# frozen_string_literal: true

require_relative "test_helper"
require_relative "orchestrator_helper"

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
    @store = CI::JobStore.new(@internal)
    @log = StringIO.new
    @dispatcher = CI::Dispatcher.new(orchestrator:, store: @store, publisher: CI::Publisher.new(@bridge),
                                     project_dir: @project, logger: Logger.new(@log))
    script_tests(examples: 3, failures: 0, exit_code: 0)
  end

  def teardown
    FileUtils.remove_entry(@root)
    super
  end

  def test_request_to_result
    put_request("job-001")
    assert_equal "job-001", @dispatcher.tick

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
    assert_equal ["job-b", "job-c", "job-a", nil], Array.new(4) { @dispatcher.tick }
    assert_equal [["job-b", 1], ["job-c", 1], ["job-a", 1]], order, "同時に動くのは 1 件だけ"
  end

  def test_finished_request_is_not_run_again
    put_request("job-001")
    @dispatcher.tick
    before = read("results/job-001/result.json")
    put_request("job-001", { "profile" => "other" })
    assert_nil @dispatcher.tick
    assert_equal before, read("results/job-001/result.json")
  end

  def test_unreadable_request_does_not_stop_others
    File.write("#{@bridge}/requests/broken.json", "{")
    put_request("job-001")
    assert_equal "job-001", @dispatcher.tick
    assert_match(/broken\.json/, @log.string)
  end

  def test_does_not_write_through_a_link_placed_by_the_agent
    outside = "#{@root}/outside"
    FileUtils.mkdir_p(outside)
    File.symlink(outside, "#{@bridge}/results/job-001")
    put_request("job-001")
    assert_raises(CI::Publisher::Unsafe) { @dispatcher.tick } # 段階 5b で、ほかのジョブを止めないようにする
    assert_empty Dir.children(outside)
  end

  private

  def put_request(id, overrides = {}, at: nil)
    path = "#{@bridge}/requests/#{id}.json"
    File.write(path, JSON.generate({ "protocol_version" => 1, "id" => id, "action" => "test", "profile" => "with-db",
                                     "scope" => { "type" => "all" } }.merge(overrides)))
    File.utime(at, at, path) if at
  end

  def read(path) = JSON.parse(File.read("#{@bridge}/#{path}"))
end
