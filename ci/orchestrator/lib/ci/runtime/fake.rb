# frozen_string_literal: true

require "fileutils"
require "pathname"

module CI
  module Runtime
    # メモリ上で状態を持つフェイク。コンテナは動かさない。
    # exec の結果は on_exec で決める。決めていないコマンドは、成功扱いにせず例外にする。
    class Fake
      Container = Struct.new(:handle, :spec, :address, :files)
      # on_exec のブロックに渡す値。files はコンテナの中のファイル（パス => 内容）で、書き換えられる。
      Call = Data.define(:command, :env, :workdir, :files, :spec, :runtime)
      Reply = Data.define(:exit_code, :stdout, :stderr, :duration_sec) do
        def initialize(exit_code: 0, stdout: "", stderr: "", duration_sec: 0.1) = super
      end

      attr_reader :events

      def initialize(images:, clock: FakeClock.new)
        @images = images
        @clock = clock
        @containers = {}
        @networks = {}
        @scripts = []
        @events = []
        @sequence = 0
      end

      # 後から足したものを優先する。
      def on_exec(command, role: nil, &block) = @scripts.unshift([command, role, block])

      def check = nil

      def image?(image) = @images.include?(image)

      def create_network(job_id)
        name = "ci-#{job_id}"
        raise StartFailed, "network already exists: #{name}" if @networks.key?(job_id)

        record(:create_network, name)
        @networks[job_id] = name
      end

      def start(spec)
        raise ImageMissing, spec.image unless image?(spec.image)
        raise StartFailed, "network not found: #{spec.network}" unless @networks.value?(spec.network)

        @sequence += 1
        handle = Handle.new(id: "fake-#{@sequence}", job_id: spec.job_id, role: spec.role)
        record(:start, spec.role)
        @containers[handle.id] = Container.new(handle, spec, "10.0.0.#{@sequence}", {})
        handle
      end

      def address(handle) = find(handle).address

      # 同じネットワークに、その接続先のコンテナがあるか（on_exec の中で使う）。
      def reachable?(spec, address)
        @containers.each_value.any? { |c| c.spec.network == spec.network && c.address == address }
      end

      def exec(handle, command, timeout:, env: {}, workdir: nil, stdout: nil, stderr: nil)
        container = find(handle)
        record(:exec, handle.role, command)
        return ExecResult.new(exit_code: 0, timed_out: false, duration_sec: 0.0) if command.first == "mkdir"

        call = Call.new(command:, env:, workdir:, files: container.files, spec: container.spec, runtime: self)
        reply = script_for(command, handle.role).call(call)
        timed_out = reply.duration_sec > timeout
        elapsed = timed_out ? timeout : reply.duration_sec
        @clock.sleep(elapsed)
        stdout << reply.stdout if stdout
        stderr << reply.stderr if stderr
        ExecResult.new(exit_code: timed_out ? nil : reply.exit_code, timed_out:, duration_sec: elapsed)
      end

      def copy_in(handle, from, to)
        raise CopyFailed, "not a directory: #{from}" unless File.directory?(from)

        files = find(handle).files
        Pathname(from).glob("**/*", File::FNM_DOTMATCH).select(&:file?).each do |path|
          files[File.join(to, path.relative_path_from(from))] = path.binread
        end
        record(:copy_in, handle.role, to)
      end

      def copy_out(handle, from, to)
        record(:copy_out, handle.role, from)
        find(handle).files.each do |path, content|
          next unless path.start_with?("#{from}/")

          dest = File.join(to, path.delete_prefix("#{from}/"))
          FileUtils.mkdir_p(File.dirname(dest))
          File.binwrite(dest, content)
        end
      end

      def logs(handle) = "fake log of #{find(handle).handle.role}\n"

      def list(job_id = nil)
        @containers.values.map(&:handle).select { |h| job_id.nil? || h.job_id == job_id }
      end

      def cleanup(job_id)
        record(:cleanup, job_id)
        @containers.delete_if { |_, c| c.handle.job_id == job_id }
        @networks.delete(job_id)
        []
      end

      private

      def record(*event) = @events << event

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
