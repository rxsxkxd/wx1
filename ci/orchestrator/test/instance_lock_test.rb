# frozen_string_literal: true

require_relative "test_helper"

class InstanceLockTest < Minitest::Test
  def test_second_instance_is_refused_until_released
    Dir.mktmpdir do |dir|
      first = CI::InstanceLock.new(dir)
      assert_raises(CI::InstanceLock::AlreadyRunning) { CI::InstanceLock.new(dir) }
      first.release
      CI::InstanceLock.new(dir).release
    end
  end
end
