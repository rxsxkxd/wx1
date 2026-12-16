# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../contract/runtime_contract"

class FakeRuntimeTest < Minitest::Test
  include RuntimeContract

  def new_runtime = CI::Runtime::Fake.new(images: [image])

  def image = "fake:local"

  def script(runtime, command, **reply) = runtime.on_exec(command) { CI::Runtime::Fake::Reply.new(**reply) }

  def script_probe(runtime, command, address)
    runtime.on_exec(command) do |call|
      CI::Runtime::Fake::Reply.new(exit_code: call.runtime.reachable?(call.spec, address) ? 0 : 1)
    end
  end

  def test_unscripted_exec_raises
    handle = start_container
    assert_raises(CI::Runtime::Error) { @rt.exec(handle, ["unknown"], timeout: 1) }
  end
end
