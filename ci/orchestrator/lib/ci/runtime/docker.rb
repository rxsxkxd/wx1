# frozen_string_literal: true

require_relative "cli"

module CI
  module Runtime
    class Docker < Cli
      private

      def default_binary = ["docker"]

      def check_args = ["version", "--format", "{{.Server.Version}}"]

      # 自動では取得しない。
      def run_args = ["--pull", "never"]

      def create_network_args(name, job_id) = ["network", "create", "--label", "#{LABEL_JOB}=#{job_id}", name]

      # --volumes: イメージの定義で自動で作られた、名前のないボリュームも消す
      def remove_args(id) = ["rm", "--force", "--volumes", id]

      def containers
        format = %({{.Names}}\t{{.Label "#{LABEL_JOB}"}}\t{{.Label "#{LABEL_ROLE}"}})
        call!(Error, "ps", "--all", "--filter", "label=#{LABEL_JOB}", "--format", format).lines(chomp: true).map do |line|
          id, job_id, role = line.split("\t")
          Handle.new(id:, job_id:, role:)
        end
      end

      def network_jobs
        call!(Error, "network", "ls", "--filter", "label=#{LABEL_JOB}", "--format", %({{.Label "#{LABEL_JOB}"}}))
          .lines(chomp: true)
      end

      def running?(handle)
        code, out, = call("inspect", "--format", "{{.State.Running}}", handle.id)
        code.zero? && out.strip == "true"
      end

      def find_address(handle)
        format = "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}"
        found = call!(StartFailed, "inspect", "--format", format, handle.id).strip
        found unless found.empty?
      end
    end
  end
end
