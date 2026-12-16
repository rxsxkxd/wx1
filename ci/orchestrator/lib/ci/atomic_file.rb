# frozen_string_literal: true

require "json"
require "securerandom"

module CI
  # 別の名前で書いてから改名する。読む側に、書きかけの内容を見せない。
  module AtomicFile
    module_function

    def write_json(path, data)
      temp = "#{path}.tmp-#{SecureRandom.hex(6)}"
      # EXCL: 先に置かれたファイルやリンクには書かない
      File.open(temp, File::WRONLY | File::CREAT | File::EXCL) do |f|
        f.write(JSON.pretty_generate(scrub(data)), "\n")
        f.fsync
      end
      File.rename(temp, path)
    rescue SystemCallError
      FileUtils.rm_f(temp)
      raise
    end

    # 製品やテストの出力には、UTF-8 でないバイトが混ざることがある。
    def scrub(value)
      case value
      when String then value.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub
      when Array then value.map { |v| scrub(v) }
      when Hash then value.to_h { |k, v| [scrub(k), scrub(v)] }
      else value
      end
    end
  end
end
