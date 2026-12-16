# frozen_string_literal: true

# 3 つの実装に共通で流すテスト。番号は orchestrator-design.md の「契約テスト」に対応する。
# 使う側のテストは、次のメソッドを用意する:
#   new_runtime           実装のインスタンス
#   image                 手元にあるイメージ（sh と sleep が動くもの）
#   script(rt, cmd, **)   フェイクに exec の結果を教える。本物では何もしない
#   script_probe(rt, cmd, address)  フェイクに、address に届けば成功すると教える。本物では何もしない
module RuntimeContract
  SERVER = ["sh", "-c", "while true; do echo hi | nc -l -p 8080; done"].freeze
  MISSING_IMAGE = "ci-contract/does-not-exist:none"

  def setup
    super
    @rt = new_runtime
    @job_ids = []
    @networks = {}
  end

  def teardown
    @job_ids.each { |id| @rt.cleanup(id) }
    super
  end

  def test_k1_exec_returns_exit_code
    handle = start_container
    [0, 3].each do |code|
      command = ["sh", "-c", "exit #{code}"]
      script(@rt, command, exit_code: code)
      result = @rt.exec(handle, command, timeout: 30)
      assert_equal code, result.exit_code
      refute result.timed_out
    end
  end

  def test_k2_exec_separates_stdout_and_stderr
    handle = start_container
    command = ["sh", "-c", "echo a; echo x >&2; echo b"]
    script(@rt, command, stdout: "a\nb\n", stderr: "x\n")
    out = StringIO.new
    err = StringIO.new
    @rt.exec(handle, command, timeout: 30, stdout: out, stderr: err)
    assert_equal ["a\nb\n", "x\n"], [out.string, err.string]
  end

  def test_k3_timeout_then_cleanup
    handle = start_container
    command = %w[sleep 60]
    script(@rt, command, duration_sec: 60)
    result = @rt.exec(handle, command, timeout: 1)
    assert_equal [true, nil], [result.timed_out, result.exit_code]
    assert_empty @rt.cleanup(handle.job_id)
    assert_empty @rt.list(handle.job_id)
  end

  # K5（失敗した後でも取り出せる）を兼ねる。
  def test_k4_k5_copies_files_in_and_out_after_failed_exec
    handle = start_container
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/in/sub")
      File.binwrite("#{dir}/in/a.txt", "hello")
      File.chmod(0o755, "#{dir}/in/a.txt")
      File.binwrite("#{dir}/in/sub/b.bin", "\x00\xFF".b)
      @rt.exec(handle, ["mkdir", "-p", "/work"], timeout: 30)
      @rt.copy_in(handle, "#{dir}/in", "/work")
      script(@rt, ["sh", "-c", "exit 1"], exit_code: 1)
      @rt.exec(handle, ["sh", "-c", "exit 1"], timeout: 30)
      FileUtils.mkdir_p("#{dir}/out")
      @rt.copy_out(handle, "/work", "#{dir}/out")
      assert_equal "hello", File.binread("#{dir}/out/a.txt")
      assert File.executable?("#{dir}/out/a.txt")
      assert_equal "\x00\xFF".b, File.binread("#{dir}/out/sub/b.bin")
    end
  end

  def test_k6_k7_address_is_reachable_only_within_the_job
    server = start_container(role: "server", command: SERVER)
    address = @rt.address(server)
    same_job = start_container(job_id: server.job_id, network: @networks[server.job_id])
    other_job = start_container
    command = ["sh", "-c", "nc -w 2 #{address} 8080 </dev/null | grep -q hi"]
    script_probe(@rt, command, address)

    reached = 10.times.any? { @rt.exec(same_job, command, timeout: 15).success? || (sleep(0.5) && false) }
    assert reached, "K6: 同じジョブのコンテナから届く"
    refute @rt.exec(other_job, command, timeout: 15).success?, "K7: 別のジョブのコンテナからは届かない"
  end

  def test_k8_missing_image_is_not_pulled
    refute @rt.image?(MISSING_IMAGE)
    assert_raises(CI::Runtime::ImageMissing) { start_container(image: MISSING_IMAGE) }
  end

  def test_k9_list_returns_only_the_given_job
    a = start_container
    b = start_container
    assert_equal [a.id], @rt.list(a.job_id).map(&:id)
    assert_empty [a.id, b.id] - @rt.list.map(&:id)
  end

  def test_k10_cleanup_is_idempotent_and_leaves_other_jobs
    a = start_container
    b = start_container
    2.times { assert_empty @rt.cleanup(a.job_id) }
    assert_empty @rt.list(a.job_id)
    refute_includes @rt.jobs, a.job_id
    assert_equal [b.id], @rt.list(b.job_id).map(&:id)
  end

  # コンテナを作る前に落ちても、ネットワークだけが残ったことに気づける。
  def test_k11_jobs_includes_network_only_job
    job_id = new_job_id
    @rt.create_network(job_id)
    assert_empty @rt.list(job_id)
    assert_includes @rt.jobs, job_id
    @rt.cleanup(job_id)
    refute_includes @rt.jobs, job_id
  end

  private

  def new_job_id = "contract-#{Process.pid}-#{@job_ids.size}".tap { |id| @job_ids << id }

  def start_container(image: self.image, role: "test", command: %w[sleep infinity], job_id: new_job_id, network: nil)
    network ||= @networks[job_id] = @rt.create_network(job_id)
    @rt.start(CI::Runtime::ContainerSpec.new(job_id:, role:, image:, command:,
                                             env: {}, network:, cpus: 1, memory_mb: 256))
  end
end
