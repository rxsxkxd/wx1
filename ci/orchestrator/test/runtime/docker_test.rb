# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../contract/runtime_contract"

# 実物に流す契約テスト。CI_CONTRACT=docker を付けたときだけ動く。イメージは取得しない。
if ENV["CI_CONTRACT"].to_s.split(",").include?("docker")
  puts `docker --version` # 結果と一緒に、確かめた版を残す
  class DockerRuntimeTest < Minitest::Test
    include RuntimeContract

    def new_runtime = CI::Runtime::Docker.new
    def image = ENV.fetch("CI_CONTRACT_IMAGE", "alpine:3.22")
    def script(...) = nil
    def script_probe(...) = nil
  end
end
