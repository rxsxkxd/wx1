# frozen_string_literal: true

require "fileutils"

module CI
  # 二重起動の防止。recover がコンテナをすべて消すので、Mac の利用者ごとに 1 つだけ動かす。
  # プロセスが落ちれば、ロックは自動で外れる。
  class InstanceLock
    class AlreadyRunning < StandardError; end

    def initialize(dir)
      FileUtils.mkdir_p(dir, mode: 0o700)
      @file = File.open(File.join(dir, "lock"), File::RDWR | File::CREAT)
      return if @file.flock(File::LOCK_EX | File::LOCK_NB)

      @file.close
      raise AlreadyRunning, "another dispatcher or ci-run is running: #{dir}"
    end

    def release = @file.close
  end
end
