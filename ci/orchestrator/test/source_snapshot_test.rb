# frozen_string_literal: true

require_relative "test_helper"

class SourceSnapshotTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir
    @from = "#{@root}/from"
    { "app/models/order.rb" => "class Order; end", "app/views/log/index.erb" => "log view", "bin/rails" => "#!",
      ".rspec" => "--color", ".git/config" => "x", "node_modules/a/b.js" => "x", "log/test.log" => "x",
      ".env" => "SECRET=1", ".env.local" => "SECRET=1", "config/master.key" => "x",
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
    assert_equal %w[.rspec app/models/order.rb app/views/log/index.erb bin/rails link],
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

  private

  def copy(name) = CI::SourceSnapshot.new.copy(@from, "#{@root}/#{name}")
end
