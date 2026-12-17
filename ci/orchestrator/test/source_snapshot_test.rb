# frozen_string_literal: true

require_relative "test_helper"

class SourceSnapshotTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir
    @from = "#{@root}/from"
    { "app/models/order.rb" => "class Order; end", "app/views/log/index.erb" => "log view", "bin/rails" => "#!",
      ".rspec" => "--color", ".git/config" => "x", "node_modules/a/b.js" => "x", "log/test.log" => "x",
      ".env" => "SECRET=1", ".claude/worktrees/x/a.rb" => "x", ".claude/skills/a.md" => "x", ".env.local" => "SECRET=1", "config/master.key" => "x",
      "config/credentials/test.key" => "x", "engines/a/node_modules/c.js" => "x" }.each do |path, content|
      FileUtils.mkdir_p(File.dirname("#{@from}/#{path}"))
      File.write("#{@from}/#{path}", content)
    end
    File.chmod(0o755, "#{@from}/bin/rails")
    File.symlink("/etc/hosts", "#{@from}/link")
  end

  def teardown = FileUtils.remove_entry(@root)

  def test_copies_source_without_secrets_and_large_directories
    copy("a")
    files = Dir.glob("#{@root}/a/**/*", File::FNM_DOTMATCH).reject { |p| File.directory?(p) }
    assert_equal %w[.claude/skills/a.md .rspec app/models/order.rb app/views/log/index.erb bin/rails link],
                 files.map { |p| p.delete_prefix("#{@root}/a/") }.sort
    assert File.executable?("#{@root}/a/bin/rails")
    assert_equal "/etc/hosts", File.readlink("#{@root}/a/link"), "リンクはたどらない"
  end

  def test_fingerprint_changes_only_with_the_source
    first = copy("a")
    File.write("#{@from}/log/test.log", "changed")
    assert_equal first, copy("b")
    File.chmod(0o755, "#{@from}/.rspec")
    second = copy("c")
    refute_equal first, second
    File.write("#{@from}/app/models/order.rb", "class Order2; end")
    refute_equal second, copy("d")
  end

  def test_retries_once_when_the_source_changes_during_copy
    assert_equal ["verified", "new"], copy_while_changing(times: 1)
    assert_equal "changed", copy_while_changing(times: 2).first
  end

  def test_additional_excludes
    CI::SourceSnapshot.new(excludes: ["/app"]).copy(@from, "#{@root}/a")
    refute File.exist?("#{@root}/a/app")
  end

  private

  def copy(name) = CI::SourceSnapshot.new.copy(@from, "#{@root}/#{name}").fingerprint

  # 写した直後に元を書き換える。2 回目の後の内容が "new" なら、やり直している。
  def copy_while_changing(times:)
    path = "#{@from}/app/models/order.rb"
    File.write(path, "old")
    snapshot = CI::SourceSnapshot.new
    count = 0
    snapshot.define_singleton_method(:copy_file) do |source, dest, stat|
      super(source, dest, stat).tap do
        File.write(path, count == 1 ? "new" : "newer") if source == path && (count += 1) <= times
      end
    end
    result = snapshot.copy(@from, "#{@root}/c")
    [result.consistency, File.read("#{@root}/c/app/models/order.rb")]
  end
end
