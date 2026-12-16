# frozen_string_literal: true

module CI
  # コンテナ IF で受け渡す値とエラー。
  #
  # 実装（FakeRuntime / DockerRuntime / AppleRuntime）が持つ操作:
  #   check                        使える状態かを確かめる
  #   image?(image)                手元にあるか（取得はしない）
  #   create_network(job_id)       ジョブ専用のネットワークを作り、名前を返す
  #   start(spec)                  起動して Handle を返す
  #   address(handle)              同じネットワークのコンテナから見た接続先
  #   exec(handle, command, timeout:, env:, workdir:, stdout:, stderr:)  ExecResult を返す
  #   copy_in(handle, from, to)    ホストのフォルダの中身を、コンテナのフォルダへ
  #   copy_out(handle, from, to)   コンテナのフォルダの中身を、ホストのフォルダへ
  #   logs(handle)                 ログの文字列
  #   list(job_id = nil)           この Orchestrator が作った Handle の一覧
  #   jobs                         コンテナかネットワークが残っているジョブの ID の一覧
  #   cleanup(job_id)              コンテナとネットワークを消す。消せなかったものの名前を返す
  #
  # 守ることは orchestrator-design.md、揃えるべき振る舞いは test/contract/runtime_contract.rb。
  module Runtime
    class Error < StandardError; end
    class Unavailable < Error; end
    class ImageMissing < Error; end
    class StartFailed < Error; end
    class CopyFailed < Error; end

    # command が nil なら、イメージの既定のコマンドを使う。
    ContainerSpec = Data.define(:job_id, :role, :image, :command, :env, :network, :cpus, :memory_mb)
    Handle = Data.define(:id, :job_id, :role)
    ExecResult = Data.define(:exit_code, :timed_out, :duration_sec) do
      def success? = !timed_out && exit_code.zero?
    end
  end
end
