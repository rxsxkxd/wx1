# frozen_string_literal: true

require "stringio"
require "tempfile"

module CI
  module Runtime
    # docker / container コマンドを呼ぶ実装の共通部分。製品ごとの差は Docker / Apple に書く。
    class Cli
      PREFIX = "ci-orch-"
      LABEL_JOB = "ci.orchestrator.job"
      LABEL_ROLE = "ci.orchestrator.role"

      SHORT_SEC = 30
      START_SEC = 120
      COPY_SEC = 300
      ADDRESS_SEC = 30

      # binary は配列。テストでは偽のコマンドに差し替える。
      def initialize(binary: default_binary, clock: SystemClock.new)
        @binary = binary
        @clock = clock
      end

      def check
        code, out, err = call(*check_args)
        # Apple Container は、停止中の理由を stdout に出す。
        raise Unavailable, "#{@binary.last} is not available: #{[err, out].map(&:strip).reject(&:empty?).first}" unless code.zero?
      end

      def image?(image)
        return true if call("image", "inspect", image).first.zero?

        check # 「イメージがない」と「製品が動いていない」を分ける
        false
      end

      def create_network(job_id)
        name = network_name(job_id)
        call!(StartFailed, *create_network_args(name, job_id))
        name
      end

      def start(spec)
        raise ImageMissing, spec.image unless image?(spec.image)

        name = "#{PREFIX}#{spec.job_id}-#{spec.role}"
        args = ["run", "--detach", "--name", name, *run_args,
                "--label", "#{LABEL_JOB}=#{spec.job_id}", "--label", "#{LABEL_ROLE}=#{spec.role}",
                "--network", spec.network, "--cpus", spec.cpus.to_s, "--memory", "#{spec.memory_mb}M",
                *env_args(spec.env), spec.image, *spec.command]
        call!(StartFailed, *args, timeout: START_SEC)
        Handle.new(id: name, job_id: spec.job_id, role: spec.role)
      end

      # 起動の直後は、まだ割り当てられていないことがある。
      def address(handle)
        deadline = @clock.now + ADDRESS_SEC
        loop do
          found = find_address(handle)
          return found if found
          raise StartFailed, "no address for #{handle.id}" if @clock.now >= deadline

          @clock.sleep(1)
        end
      end

      def exec(handle, command, timeout:, env: {}, workdir: nil, stdout: nil, stderr: nil)
        args = ["exec", *env_args(env), *(workdir ? ["--workdir", workdir] : []), handle.id, *command]
        result = spawn(args, timeout:, stdout:, stderr:)
        # コンテナや製品が落ちても、コマンドは 0 以外で終わる。中のコマンドの失敗と取り違えないようにする。
        ensure_running(handle) unless result.timed_out || result.exit_code.zero?
        ExecResult.new(exit_code: result.exit_code, timed_out: result.timed_out, duration_sec: result.duration_sec)
      end

      # 製品の copy 命令は仕様の差があるので使わない。exec に tar を流す（コンテナの中に tar が要る）。
      def copy_in(handle, from, to)
        raise CopyFailed, "not a directory: #{from}" unless File.directory?(from)

        with_archive do |archive|
          host_tar("--no-xattrs", "-cf", archive, "-C", from, ".")
          File.open(archive, "rb") do |stdin|
            container_tar(handle, ["-x", "-o", "-f", "-", "-C", to], interactive: true, stdin:)
          end
        end
      end

      def copy_out(handle, from, to)
        with_archive do |archive|
          File.open(archive, "wb") { |stdout| container_tar(handle, ["-c", "-f", "-", "-C", from, "."], stdout:) }
          host_tar("-xof", archive, "-C", to)
        end
      end

      def logs(handle)
        _, out, err = call("logs", handle.id)
        out + err
      end

      def list(job_id = nil) = containers.select { |h| job_id.nil? || h.job_id == job_id }

      def jobs = (containers.map(&:job_id) + network_jobs).uniq

      def cleanup(job_id)
        list(job_id).each { |handle| call(*remove_args(handle.id)) }
        call("network", "rm", network_name(job_id)) if network_jobs.include?(job_id)
        list(job_id).map(&:id) + network_jobs.select { |id| id == job_id }.map { |id| network_name(id) }
      end

      private

      def run_args = []

      def network_name(job_id) = "#{PREFIX}#{job_id}"

      def env_args(env) = env.flat_map { |key, value| ["--env", "#{key}=#{value}"] }

      def ensure_running(handle)
        return if running?(handle)

        check
        raise Error, "container stopped: #{handle.id}"
      end

      # 終了コード、stdout、stderr を返す。
      def call(*args, timeout: SHORT_SEC)
        out = StringIO.new
        err = StringIO.new
        result = spawn(args, timeout:, stdout: out, stderr: err)
        raise Unavailable, "no response in #{timeout}s: #{args.first(2).join(" ")}" if result.timed_out

        [result.exit_code, out.string.force_encoding(Encoding::UTF_8), err.string.force_encoding(Encoding::UTF_8)]
      end

      def call!(error, *args, timeout: SHORT_SEC)
        code, out, err = call(*args, timeout:)
        return out if code.zero?

        check
        raise error, "#{args.first(2).join(" ")} failed (#{code}): #{err.strip}"
      end

      def spawn(args, **)
        Command.run([*@binary, *args], **)
      rescue Errno::ENOENT
        raise Unavailable, "command not found: #{@binary.first}"
      end

      def with_archive
        Dir.mktmpdir("ci-orch") { |dir| yield File.join(dir, "files.tar") }
      end

      def container_tar(handle, tar_args, interactive: false, **io)
        err = StringIO.new
        args = ["exec", *(interactive ? ["--interactive"] : []), handle.id, "tar", *tar_args]
        result = spawn(args, timeout: COPY_SEC, stderr: err, **io)
        raise Unavailable, "no response in #{COPY_SEC}s: copy" if result.timed_out
        return if result.exit_code.zero?

        ensure_running(handle)
        raise CopyFailed, "tar in container failed (#{result.exit_code}): #{err.string.strip}"
      end

      def host_tar(*args)
        err = StringIO.new
        # COPYFILE_DISABLE: macOS の属性を「._」で始まるファイルとして入れない
        result = Command.run(["tar", *args], timeout: COPY_SEC, stderr: err, env: { "COPYFILE_DISABLE" => "1" })
        raise CopyFailed, "tar on host failed: #{err.string.strip}" unless result.exit_code&.zero?
      end
    end
  end
end
