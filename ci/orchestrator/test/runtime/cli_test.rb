# frozen_string_literal: true

require "rbconfig"
require_relative "../test_helper"

# 偽のコマンドを相手に、引数の組み立てと出力の読み取りを確かめる。
# 実物の出力が想定どおりかは、docker_test.rb / apple_test.rb の契約テストで確かめる。
module CliRuntimeTests
  Rt = CI::Runtime
  STUB = File.expand_path("../fixtures/bin/stub-cli.rb", __dir__)

  def setup
    @dir = Dir.mktmpdir
    @replies = []
    @rt = runtime_class.new(binary: [RbConfig.ruby, "--disable-gems", STUB, @dir], clock: CI::FakeClock.new)
    @handle = Rt::Handle.new(id: "ci-orch-j1-test", job_id: "j1", role: "test")
    write_replies
  end

  def teardown = FileUtils.remove_entry(@dir)

  def test_start_passes_limits_labels_and_env_as_separate_arguments
    handle = @rt.start(spec(env: { "PASS" => "a b;$(x)" }, command: %w[sleep infinity]))
    args = calls.find { |c| c.first == "run" }
    assert_equal "ci-orch-j1-test", handle.id
    assert_equal ["img:local", "sleep", "infinity"], args.last(3)
    [%w[--name ci-orch-j1-test], %w[--cpus 2], %w[--memory 512M], %w[--network net],
     %w[--label ci.orchestrator.job=j1], %w[--label ci.orchestrator.role=test], ["--env", "PASS=a b;$(x)"]].each do |pair|
      assert_includes args.each_cons(2).to_a, pair
    end
  end

  def test_missing_image_does_not_run
    reply(%w[image inspect], "exit" => 1)
    assert_raises(Rt::ImageMissing) { @rt.start(spec) }
    refute(calls.any? { |c| c.first == "run" })
  end

  def test_unavailable_is_not_reported_as_missing_image
    reply(%w[image inspect], "exit" => 1)
    reply(check_command, "exit" => 1, "stderr" => "not running")
    assert_raises(Rt::Unavailable) { @rt.start(spec) }
  end

  def test_run_failure
    reply(%w[run], "exit" => 125, "stderr" => "no space")
    assert_match(/no space/, assert_raises(Rt::StartFailed) { @rt.start(spec) }.message)
  end

  def test_command_not_found
    assert_raises(Rt::Unavailable) { runtime_class.new(binary: ["/no/such/command"]).check }
  end

  def test_exec_returns_exit_code_while_container_runs
    container_running
    reply(%w[exec], "exit" => 3, "stdout" => "out")
    out = StringIO.new
    result = @rt.exec(@handle, %w[run-tests], timeout: 10, env: { "A" => "1" }, workdir: "/src", stdout: out)
    assert_equal [3, false, "out"], [result.exit_code, result.timed_out, out.string]
    assert_includes calls, %w[exec --env A=1 --workdir /src ci-orch-j1-test run-tests]
  end

  def test_exec_failure_after_container_died_is_not_a_test_failure
    container_stopped
    reply(%w[exec], "exit" => 1)
    assert_raises(Rt::Error) { @rt.exec(@handle, %w[run-tests], timeout: 10) }
  end

  def test_exec_timeout
    reply(%w[exec], "sleep" => 30)
    result = @rt.exec(@handle, %w[run-tests], timeout: 0.5)
    assert_equal [true, nil], [result.timed_out, result.exit_code]
  end

  def test_copy_in_streams_an_archive_without_mac_attributes
    Dir.mktmpdir do |src|
      File.write("#{src}/run.sh", "x")
      File.chmod(0o755, "#{src}/run.sh")
      system("xattr", "-w", "user.test", "1", "#{src}/run.sh") if RUBY_PLATFORM.include?("darwin")
      @rt.copy_in(@handle, src, "/src")
    end
    assert_includes calls, %w[exec --interactive ci-orch-j1-test tar -x -o -f - -C /src]
    listing = IO.popen(["tar", "-tvf", "#{@dir}/stdin"], &:read)
    assert_match(/^-rwxr-xr-x.*run\.sh$/, listing)
    refute_match(/\._/, listing)
  end

  def test_copy_out_extracts_the_archive
    Dir.mktmpdir do |work|
      FileUtils.mkdir_p(["#{work}/in", "#{work}/out"])
      File.write("#{work}/in/report.json", "{}")
      system("tar", "-cf", "#{work}/a.tar", "-C", "#{work}/in", ".", exception: true)
      reply(%w[exec], "stdout_file" => "#{work}/a.tar")
      @rt.copy_out(@handle, "/results", "#{work}/out")
      assert_equal "{}", File.read("#{work}/out/report.json")
    end
  end

  def test_copy_failure
    container_running
    reply(%w[exec], "exit" => 2, "stderr" => "tar: not found")
    Dir.mktmpdir { |to| assert_raises(Rt::CopyFailed) { @rt.copy_out(@handle, "/results", to) } }
  end

  def test_list_and_jobs_ignore_other_containers_and_networks
    listing
    assert_equal [@handle], @rt.list("j1")
    assert_equal [], @rt.list("other")
    assert_equal %w[j1 j2], @rt.jobs, "j2 はネットワークだけが残ったジョブ"
  end

  def test_cleanup_reports_what_is_left
    listing # 消しても残り続ける場合
    assert_equal %w[ci-orch-j1-test ci-orch-j1], @rt.cleanup("j1")
    removed = calls.select { |c| c.include?("rm") }
    assert_equal %w[ci-orch-j1-test ci-orch-j1], removed.map(&:last), "ほかのものには触れない"
  end

  private

  def reply(match, options) = @replies.unshift({ "match" => match }.merge(options)).then { write_replies }

  def write_replies = File.write("#{@dir}/replies.json", JSON.generate(@replies))

  def calls = File.readlines("#{@dir}/log.jsonl").map { |line| JSON.parse(line) }

  def spec(**overrides)
    Rt::ContainerSpec.new(job_id: "j1", role: "test", image: "img:local", command: nil, env: {},
                          network: "net", cpus: 2, memory_mb: 512, **overrides)
  end
end

class DockerCliTest < Minitest::Test
  include CliRuntimeTests

  def runtime_class = CI::Runtime::Docker
  def check_command = %w[version]
  def container_running = reply(%w[inspect], "stdout" => "true\n")
  def container_stopped = reply(%w[inspect], "stdout" => "false\n")

  def listing
    reply(%w[ps], "stdout" => "ci-orch-j1-test\tj1\ttest\n")
    reply(%w[network ls], "stdout" => "j1\nj2\n")
  end

  def test_never_pulls
    @rt.start(spec)
    assert_includes calls.last.each_cons(2).to_a, %w[--pull never]
  end

  def test_address
    reply(%w[inspect], "stdout" => "172.18.0.2\n")
    assert_equal "172.18.0.2", @rt.address(@handle)
  end
end

class AppleCliTest < Minitest::Test
  include CliRuntimeTests

  def runtime_class = CI::Runtime::Apple
  def check_command = %w[system status]
  def container_running = reply(%w[list --quiet], "stdout" => "ci-orch-j1-test\n")
  def container_stopped = reply(%w[list --quiet], "stdout" => "other\n")

  def listing
    mine = { "configuration" => { "id" => "ci-orch-j1-test", "labels" => {
      "ci.orchestrator.job" => "j1", "ci.orchestrator.role" => "test"
    } } }
    other = { "configuration" => { "id" => "postgres", "labels" => {} } }
    reply(%w[list --all], "stdout" => JSON.generate([mine, other]))
    reply(%w[network ls], "stdout" => "NETWORK     SUBNET\nappnet      192.168.66.0/24\nci-orch-j1  192.168.67.0/24\nci-orch-j2  192.168.68.0/24\n")
  end

  def test_reason_on_stdout_is_reported
    reply(%w[system status], "exit" => 1, "stdout" => "apiserver is not running\n")
    assert_match(/apiserver is not running/, assert_raises(CI::Runtime::Unavailable) { @rt.check }.message)
  end

  def test_address_drops_the_prefix_length
    reply(%w[inspect], "stdout" => '[{"status": {"networks": [{"ipv4Address": "192.168.66.4/24"}]}}]')
    assert_equal "192.168.66.4", @rt.address(@handle)
  end

  def test_address_gives_up_when_never_assigned
    reply(%w[inspect], "stdout" => '[{"status": {"networks": []}}]')
    assert_raises(CI::Runtime::StartFailed) { @rt.address(@handle) }
  end
end
