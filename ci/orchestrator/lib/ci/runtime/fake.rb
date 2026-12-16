# frozen_string_literal: true

require "fileutils"
require "pathname"

module CI
  module Runtime
    # メモリ上で状態を持つフェイク。コンテナは動かさない。
    # exec の結果は on_exec で決める。決めていないコマンドは、成功扱いにせず例外にする。
    class Fake
      Container = Struct.new(:handle, :spec, :address, :files, :modes)
      # on_exec のブロックに渡す値。files はコンテナの中のファイル（パス => 内容）で、書き換えられる。
      Call = Data.define(:command, :env, :workdir, :files, :spec, :runtime)
      Reply = Data.define(:exit_code, :stdout, :stderr, :duration_sec) do
        def initialize(exit_code: 0, stdout: "", stderr: "", duration_sec: 0.1) = super
      end

      Fault = Struct.new(:operation, :role, :error, :after)

      UNRESPONSIVE_SEC = 30

      attr_reader :events

      def initialize(images:, clock: FakeClock.new)
        @images = images
        @clock = clock
        @containers = {}
        @networks = {}
        @scripts = []
        @faults = []
        @stuck_roles = []
        @unresponsive = false
        @events = []
        @sequence = 0
      end

      # 後から足したものを優先する。
      def on_exec(command, role: nil, &block) = @scripts.unshift([command, role, block])

      # 操作を失敗させる。after: true なら、操作の効果が残った後で失敗する（作りかけで残る場合）。
      def fail_on(operation, error, role: nil, after: false) = @faults << Fault.new(operation, role, error, after)

      # その役割のコンテナを、cleanup で消せないようにする。
      def stick(role) = @stuck_roles << role

      # 製品が応答しない状態にする。本物の実装は制限時間で抜けて Unavailable にするので、それをまねる。
      def unresponsive! = @unresponsive = true

      # 失敗の設定をすべて解く（製品が復旧した状態）。
      def recover!
        @unresponsive = false
        @faults.clear
        @stuck_roles.clear
      end

      def check = guard(:check)

      def image?(image)
        guard(:image?)
        @images.include?(image)
      end

      def create_network(job_id)
        guard(:create_network)
        name = "ci-#{job_id}"
        raise StartFailed, "network already exists: #{name}" if @networks.key?(job_id)

        record(:create_network, name)
        @networks[job_id] = name
        guard(:create_network, after: true)
        name
      end

      def start(spec)
        guard(:start, role: spec.role)
        raise ImageMissing, spec.image unless image?(spec.image)
        raise StartFailed, "network not found: #{spec.network}" unless @networks.value?(spec.network)

        @sequence += 1
        handle = Handle.new(id: "fake-#{@sequence}", job_id: spec.job_id, role: spec.role)
        record(:start, spec.role)
        @containers[handle.id] = Container.new(handle, spec, "10.0.0.#{@sequence}", {}, {})
        guard(:start, role: spec.role, after: true)
        handle
      end

      def address(handle)
        guard(:address, role: handle.role)
        find(handle).address
      end

      # 同じネットワークに、その接続先のコンテナがあるか（on_exec の中で使う）。
      def reachable?(spec, address)
        @containers.each_value.any? { |c| c.spec.network == spec.network && c.address == address }
      end

      def exec(handle, command, timeout:, env: {}, workdir: nil, stdout: nil, stderr: nil)
        guard(:exec, role: handle.role)
        container = find(handle)
        record(:exec, handle.role, command)
        return ExecResult.new(exit_code: 0, timed_out: false, duration_sec: 0.0) if command.first == "mkdir"

        call = Call.new(command:, env:, workdir:, files: container.files, spec: container.spec, runtime: self)
        reply = script_for(command, handle.role).call(call)
        guard(:exec, role: handle.role) # 実行の途中で応答しなくなった場合
        timed_out = reply.duration_sec > timeout
        elapsed = timed_out ? timeout : reply.duration_sec
        @clock.sleep(elapsed)
        stdout << reply.stdout if stdout
        stderr << reply.stderr if stderr
        ExecResult.new(exit_code: timed_out ? nil : reply.exit_code, timed_out:, duration_sec: elapsed)
      end

      def copy_in(handle, from, to)
        guard(:copy_in, role: handle.role)
        raise CopyFailed, "not a directory: #{from}" unless File.directory?(from)

        container = find(handle)
        Pathname(from).glob("**/*", File::FNM_DOTMATCH).select(&:file?).each do |path|
          dest = File.join(to, path.relative_path_from(from))
          container.files[dest] = path.binread
          container.modes[dest] = path.stat.mode & 0o777
        end
        record(:copy_in, handle.role, to)
      end

      def copy_out(handle, from, to)
        guard(:copy_out, role: handle.role)
        record(:copy_out, handle.role, from)
        container = find(handle)
        container.files.each do |path, content|
          next unless path.start_with?("#{from}/")

          dest = File.join(to, path.delete_prefix("#{from}/"))
          FileUtils.mkdir_p(File.dirname(dest))
          File.binwrite(dest, content)
          File.chmod(container.modes[path], dest) if container.modes[path]
        end
      end

      def logs(handle)
        guard(:logs, role: handle.role)
        "fake log of #{find(handle).handle.role}\n"
      end

      def list(job_id = nil)
        guard(:list)
        @containers.values.map(&:handle).select { |h| job_id.nil? || h.job_id == job_id }
      end

      def jobs
        guard(:jobs)
        (@containers.values.map { |c| c.handle.job_id } + @networks.keys).uniq
      end

      def cleanup(job_id)
        guard(:cleanup)
        record(:cleanup, job_id)
        mine = @containers.values.select { |c| c.handle.job_id == job_id }
        stuck, removable = mine.partition { |c| @stuck_roles.include?(c.handle.role) }
        removable.each { |c| @containers.delete(c.handle.id) }
        return stuck.map { |c| c.handle.role } + [@networks[job_id]] if stuck.any? # 使われているネットワークも残る

        @networks.delete(job_id)
        []
      end

      private

      def record(*event) = @events << event

      def guard(operation, role: nil, after: false)
        if @unresponsive
          @clock.sleep(UNRESPONSIVE_SEC)
          raise Unavailable, "no response: #{operation}"
        end
        fault = @faults.find { |f| f.operation == operation && f.after == after && (f.role.nil? || f.role == role) }
        raise fault.error if fault
      end

      def find(handle)
        @containers.fetch(handle.id) { raise Error, "container not found: #{handle.id}" }
      end

      def script_for(command, role)
        found = @scripts.find { |c, r, _| c == command && (r.nil? || r == role) }
        raise Error, "unscripted exec on #{role}: #{command.inspect}" unless found

        found.last
      end
    end
  end
end
