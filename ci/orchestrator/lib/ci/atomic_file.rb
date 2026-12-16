# frozen_string_literal: true

require "json"

module CI
  # 別の名前で書いてから改名する。読む側に、書きかけの内容を見せない。
  module AtomicFile
    module_function

    def write_json(path, data)
      temp = "#{path}.tmp-#{Process.pid}"
      File.open(temp, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW) do |f|
        f.write(JSON.pretty_generate(data), "\n")
        f.fsync
      end
      File.rename(temp, path)
    end
  end
end
