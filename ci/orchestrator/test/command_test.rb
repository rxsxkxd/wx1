# frozen_string_literal: true

require_relative "test_helper"

class CommandTest < Minitest::Test
  def test_exit_code_and_streams
    out = StringIO.new
    err = StringIO.new
    result = CI::Command.run(["sh", "-c", "echo a; echo x >&2; exit 3"], timeout: 10, stdout: out, stderr: err)
    assert_equal [3, false, "a\n", "x\n"], [result.exit_code, result.timed_out, out.string, err.string]
  end

  def test_arguments_do_not_go_through_a_shell
    out = StringIO.new
    CI::Command.run(["printf", "%s", "$(echo hi); *"], timeout: 10, stdout: out)
    assert_equal "$(echo hi); *", out.string
  end

  def test_large_output_does_not_block
    out = StringIO.new
    CI::Command.run(["sh", "-c", "head -c 1000000 /dev/zero"], timeout: 10, stdout: out)
    assert_equal 1_000_000, out.string.bytesize
  end

  def test_timeout_kills_children_too
    Dir.mktmpdir do |dir|
      started = CI::Command.now
      result = CI::Command.run(["sh", "-c", "sleep 60 & echo $! > #{dir}/pid; wait"], timeout: 0.5)
      assert_equal [true, nil], [result.timed_out, result.exit_code]
      assert_operator CI::Command.now - started, :<, 10
      assert_raises(Errno::ESRCH) { 50.times { Process.kill(0, Integer(File.read("#{dir}/pid"))) && sleep(0.05) } }
    end
  end

  def test_background_child_holding_the_pipe_does_not_block
    started = CI::Command.now
    result = CI::Command.run(["sh", "-c", "sleep 8 & exit 0"], timeout: 60)
    assert_equal 0, result.exit_code
    assert_operator CI::Command.now - started, :<, 5
  end

  def test_killed_by_signal
    assert_equal 137, CI::Command.run(["sh", "-c", "kill -9 $$"], timeout: 10).exit_code
  end
end
