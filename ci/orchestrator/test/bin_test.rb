# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "timeout"

# コマンドの起動と終了。HOME と docker を差し替え、本物の内部フォルダと製品には触れない。
class BinTest < Minitest::Test
  BIN = File.expand_path("../bin", __dir__)

  def setup
    @root = File.realpath(Dir.mktmpdir)
    @home = "#{@root}/Library/Application Support/ci-orchestrator"
    @project = "#{@root}/project"
    FileUtils.mkdir_p(["#{@home}/profiles", @project, "#{@root}/bin"])
    FileUtils.cp(File.expand_path("fixtures/profiles/with-db.yml", __dir__), "#{@home}/profiles")
    File.write("#{@root}/bin/docker", "#!/bin/sh\necho 'daemon is not running' >&2\nexit 1\n")
    File.chmod(0o755, "#{@root}/bin/docker")
    @env = { "HOME" => @root, "PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}" }
    config("project_dir" => @project, "runtime" => "docker")
  end

  def teardown = FileUtils.remove_entry(@root)

  def test_dispatcher_waits_for_the_runtime_and_stops_on_sigterm
    with_dispatcher do |pid, log|
      health = JSON.parse(File.read("#{@project}/.agent-bridge/health.json"))
      assert_match(/daemon is not running/, health["runtime"])

      _, err, status = run_bin("ci-dispatcher")
      assert_equal [2, true], [status.exitstatus, err.include?("another dispatcher")]
      _, err, status = run_bin("ci-run", "--runtime", "docker", "--profiles", "x", "--profile", "x", "--source", "x", "--out", "x")
      assert_equal [2, true], [status.exitstatus, err.include?("another dispatcher")]

      Process.kill(:TERM, pid)
      _, status = Timeout.timeout(10) { Process.wait2(pid) }
      assert_equal 0, status.exitstatus, File.read(log)
      refute File.exist?("#{@project}/.agent-bridge/health.json")
    end
  end

  def test_bad_config_is_refused
    { { "project_dir" => "relative", "runtime" => "docker" } => /project_dir must be/,
      { "project_dir" => @root, "runtime" => "docker" } => /must not contain/,
      { "project_dir" => @project, "runtime" => "podman" } => /runtime must be/,
      { "project_dir" => @project, "runtime" => "docker", "exclude" => [] } => /unknown keys/,
      { "project_dir" => @project, "runtime" => "docker", "excludes" => "x" } => /excludes must be/,
      { "project_dir" => @project, "runtime" => "docker", "default_profile" => "x" } => /default_profile must be/ }.each do |data, message|
      config(data)
      _, err, status = run_bin("ci-dispatcher")
      assert_equal 2, status.exitstatus
      assert_match message, err
    end
  end

  def test_bad_profile_is_refused
    File.write("#{@home}/profiles/broken.yml", "name: broken\n")
    _, err, status = run_bin("ci-dispatcher")
    assert_equal 2, status.exitstatus
    assert_match(/broken: key not found/, err)
  end

  private

  def config(data) = File.write("#{@home}/config.yml", YAML.dump(data))

  # 終わらなければ止めて失敗にする。
  def run_bin(name, *args)
    Open3.popen3(@env, "#{BIN}/#{name}", *args) do |stdin, out, err, wait|
      stdin.close
      unless wait.join(10)
        Process.kill(:KILL, wait.pid)
        flunk "#{name} did not exit"
      end
      [out.read, err.read, wait.value]
    end
  end

  def with_dispatcher
    log = "#{@root}/log"
    pid = Process.spawn(@env, "#{BIN}/ci-dispatcher", err: log)
    Timeout.timeout(10) { sleep 0.05 until File.exist?("#{@project}/.agent-bridge/health.json") }
    yield pid, log
  ensure
    begin
      Process.kill(:KILL, pid)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end
end
