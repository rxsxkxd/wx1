# frozen_string_literal: true

# 偽の docker / container コマンド。呼ばれた引数を log.jsonl に残し、replies.json の最初に合う返事をする。
# 返事の "match" は引数の先頭部分。どれにも合わなければ、何も出さずに成功する。
require "json"

dir, *args = ARGV
input = args.include?("--interactive") ? $stdin.binmode.read : nil
File.binwrite(File.join(dir, "stdin"), input) if input
File.open(File.join(dir, "log.jsonl"), "a") { |f| f.puts(JSON.generate(args)) }
reply = JSON.parse(File.read(File.join(dir, "replies.json"))).find { |r| args.first(r["match"].size) == r["match"] } || {}
sleep reply["sleep"] if reply["sleep"]
$stdout.binmode.write(reply["stdout_file"] ? File.binread(reply["stdout_file"]) : reply["stdout"].to_s)
$stderr.write(reply["stderr"].to_s)
exit reply.fetch("exit", 0)
