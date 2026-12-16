# frozen_string_literal: true

require "find"

module CI
  # 共有フォルダに写してよい成果物を選ぶ。テストコードが作るファイルなので、種類・大きさ・数を信用しない。
  module Artifacts
    MAX_BYTES = 20 * 1024 * 1024
    MAX_FILES = 200

    module_function

    # dir からの相対パスで [写すもの, 写さないもの] を返す。小さいものから選ぶ。
    def select(dir)
      return [[], []] unless Dir.exist?(dir)

      entries = Find.find(dir).drop(1).filter_map do |path|
        stat = File.lstat(path)
        [stat.file? ? stat.size : nil, path.delete_prefix("#{dir}/")] unless stat.directory?
      end
      total = 0
      kept, omitted = entries.sort_by { |size, path| [size || 0, path] }.partition.with_index do |(size, path), index|
        next false if size.nil? || index >= MAX_FILES || !path.valid_encoding?

        (total += size) <= MAX_BYTES
      end
      [kept, omitted].map { |list| list.map(&:last).sort }
    end
  end
end
