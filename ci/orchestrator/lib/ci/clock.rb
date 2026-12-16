# frozen_string_literal: true

module CI
  # 経過時間を測る時計。テストでは FakeClock に差し替え、実際には待たない。
  class SystemClock
    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def sleep(sec) = Kernel.sleep(sec)
  end

  class FakeClock
    attr_reader :now

    def initialize = @now = 0.0

    def sleep(sec) = @now += sec
  end
end
