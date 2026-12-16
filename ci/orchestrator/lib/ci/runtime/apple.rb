# frozen_string_literal: true

require "json"
require_relative "cli"

module CI
  module Runtime
    # Apple Container（container コマンド）。
    # 1.8.0 の実物で確かめた（2026-12-16）。
    class Apple < Cli
      private

      def default_binary = ["container"]

      def check_args = ["system", "status"]

      # ラベルを付けられるか確かめていないので、名前の接頭辞で見分ける。
      def create_network_args(name, _job_id) = ["network", "create", name]

      def remove_args(id) = ["rm", "--force", id]

      def containers
        parse(call!(Error, "list", "--all", "--format", "json")).filter_map do |item|
          config = item.fetch("configuration")
          labels = config.fetch("labels")
          next unless labels.key?(LABEL_JOB)

          Handle.new(id: config.fetch("id"), job_id: labels[LABEL_JOB], role: labels[LABEL_ROLE])
        end
      end

      # 1 列目が名前の表が出る。
      def network_jobs
        call!(Error, "network", "ls").lines.drop(1).filter_map do |line|
          name = line.split.first
          name.delete_prefix(PREFIX) if name&.start_with?(PREFIX)
        end
      end

      def running?(handle)
        call!(Error, "list", "--quiet").lines(chomp: true).include?(handle.id)
      end

      def find_address(handle)
        item = parse(call!(StartFailed, "inspect", handle.id)).first
        item&.dig("status", "networks", 0, "ipv4Address")&.split("/")&.first
      end

      def parse(json)
        JSON.parse(json)
      rescue JSON::ParserError => e
        raise Error, "unexpected output: #{e.message}"
      end
    end
  end
end
