# frozen_string_literal: true

# 3 つの実装に共通で流すテスト。番号は orchestrator-design.md の「契約テスト」に対応する。
# 使う側のテストは、次のメソッドを用意する:
#   new_runtime           実装のインスタンス
#   image                 手元にあるイメージ（sh と sleep が動くもの）
#   script(rt, cmd, **)   フェイクに exec の結果を教える。本物では何もしない
# K3・K6・K7 は、本物の実装を作る段階 3 で足す。
module RuntimeContract
  MISSING_IMAGE = "ci-contract/does-not-exist:none"

  def setup
    super
    @rt = new_runtime
    @job_ids = []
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

  # K5（失敗した後でも取り出せる）を兼ねる。実行権限の確認は段階 3 で足す。
  def test_k4_k5_copies_files_in_and_out_after_failed_exec
    handle = start_container
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/in/sub")
      File.binwrite("#{dir}/in/a.txt", "hello")
      File.binwrite("#{dir}/in/sub/b.bin", "\x00\xFF".b)
      @rt.exec(handle, ["mkdir", "-p", "/work"], timeout: 30)
      @rt.copy_in(handle, "#{dir}/in", "/work")
      script(@rt, ["sh", "-c", "exit 1"], exit_code: 1)
      @rt.exec(handle, ["sh", "-c", "exit 1"], timeout: 30)
      FileUtils.mkdir_p("#{dir}/out")
      @rt.copy_out(handle, "/work", "#{dir}/out")
      assert_equal "hello", File.binread("#{dir}/out/a.txt")
      assert_equal "\x00\xFF".b, File.binread("#{dir}/out/sub/b.bin")
    end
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

  def start_container(image: self.image)
    job_id = new_job_id
    network = @rt.create_network(job_id)
    @rt.start(CI::Runtime::ContainerSpec.new(job_id:, role: "test", image:, command: %w[sleep infinity],
                                             env: {}, network:, cpus: 1, memory_mb: 256))
  end
end
