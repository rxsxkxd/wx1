# frozen_string_literal: true

module CI
  # 制限時間つきの外部コマンド実行。docker / container の起動は、必ずここを通す。
  module Command
    Result = Data.define(:exit_code, :timed_out, :duration_sec)

    KILL_GRACE_SEC = 2

    module_function

    # argv は配列で、シェルを通さない。stdin は読み取り用に開いた File、stdout / stderr は << できるもの。
    # シグナルで終わったときの exit_code は、シェルと同じく 128 + シグナル番号にする。
    def run(argv, timeout:, stdin: nil, stdout: nil, stderr: nil, env: {})
      started = now
      out_r, out_w = IO.pipe(binmode: true)
      err_r, err_w = IO.pipe(binmode: true)
      pid = Process.spawn(env, [argv.first, argv.first], *argv.drop(1),
                          in: stdin || File::NULL, out: out_w, err: err_w, pgroup: true)
      [out_w, err_w].each(&:close)
      pumps = [pump(out_r, stdout), pump(err_r, stderr)]
      status = wait(pid, started + timeout)
      timed_out = status.nil?
      code = status.exitstatus || (128 + status.termsig) if status
      Result.new(exit_code: code, timed_out:, duration_sec: now - started)
    ensure
      terminate(pid) if pid && status.nil? # 時間切れと、割り込みで抜けるとき
      drain(pumps, pid) if pumps
      [out_r, out_w, err_r, err_w].compact.each { |io| io.close unless io.closed? }
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def pump(io, sink)
      Thread.new do
        while (chunk = io.readpartial(65_536))
          sink << chunk if sink
        end
      rescue EOFError, IOError
        nil
      end
    end

    # 残りの出力を読み切る。子孫がパイプを持ち続けているときは、待たずに止める。
    def drain(pumps, pid)
      deadline = now + KILL_GRACE_SEC
      return if pumps.map { |t| t.join([deadline - now, 0].max) }.all?

      begin
        Process.kill(:KILL, -pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
      pumps.each(&:kill)
    end

    def wait(pid, deadline)
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status if status
        return nil if now >= deadline

        sleep 0.02
      end
    end

    # プロセスグループごと止める。
    def terminate(pid)
      Process.kill(:TERM, -pid)
      Process.kill(:KILL, -pid) unless wait(pid, now + KILL_GRACE_SEC)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end
end
