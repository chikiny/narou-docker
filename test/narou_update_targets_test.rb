# frozen_string_literal: true

# bin/narou-update-targets.rb と、それを使う narou-scheduler.sh の更新の依頼のテスト。実行方法は test_helper.rb の冒頭を参照。

require_relative "test_helper"

class NarouUpdateTargetsTest < Minitest::Test
  include EpubSorterTestHelper

  TARGETS = File.join(EpubSorterTestHelper::BIN_DIR, "narou-update-targets.rb")
  SCHEDULER = File.join(EpubSorterTestHelper::BIN_DIR, "narou-scheduler.sh")
  NOVELS = [
    { id: 0, author: "A", title: "なろう", sitename: "小説家になろう" },
    { id: 1, author: "B", title: "ハーメルン", sitename: "ハーメルン" },
    { id: 2, author: "C", title: "凍結中", sitename: "カクヨム", frozen: true },
    { id: 10, author: "D", title: "カクヨム", sitename: "カクヨム" },
  ].freeze

  def setup
    @tmp = Dir.mktmpdir("narou-update-targets")
    @novel = File.join(@tmp, "novel")
  end

  def teardown
    FileUtils.rm_rf(@tmp)
  end

  def run_targets(*args)
    Open3.capture3("ruby", TARGETS, "--novel-dir", @novel, *args)
  end

  # curl を偽物に替えて --now を動かし、送った引数を返す（送らなければ nil）
  def run_scheduler(exclude)
    bin = File.join(@tmp, "bin")
    log = File.join(@tmp, "curl.log")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "curl"), %(#!/bin/bash\nprintf '%s\\n' "$@" >> "#{log}"\nprintf 200\n))
    File.write(File.join(bin, "sleep"), "#!/bin/bash\n")
    FileUtils.chmod(0o755, [File.join(bin, "curl"), File.join(bin, "sleep")])
    FileUtils.ln_sf(TARGETS, File.join(bin, "narou-update-targets.rb"))
    env = { "PATH" => "#{bin}:#{ENV["PATH"]}", "NAROU_NOVEL_DIR" => @novel, "NAROU_UPDATE_EXCLUDE_SITES" => exclude }
    out, err, = Open3.capture3(env, "bash", SCHEDULER, "--now")
    [File.exist?(log) ? File.read(log).lines(chomp: true) : nil, (out + err).force_encoding("UTF-8")]
  end

  def test_excludes_sites_and_frozen
    make_novel_dir(@novel, NOVELS)
    out, err, status = run_targets("--exclude-sites", "ハーメルン")
    assert status.success?, err
    assert_equal "0\n10\n", out
    out, = run_targets("--exclude-sites", "ハーメルン", "--include-frozen")
    assert_equal "0\n2\n10\n", out
    out, = run_targets("--exclude-sites", "ハーメルン カクヨム", "--include-frozen")
    assert_equal "0\n", out
  end

  def test_warns_unknown_site
    make_novel_dir(@novel, NOVELS)
    _, err, = run_targets("--exclude-sites", "ハメルン")
    assert_match(/ハメルン の作品はありません/, err.force_encoding("UTF-8"))
  end

  def test_exit_codes
    assert_equal 2, run_targets[2].exitstatus
    make_novel_dir(@novel, NOVELS)
    File.write(File.join(@novel, ".narou", "database.yaml"), "{ broken")
    out, _, status = run_targets
    assert_equal [3, ""], [status.exitstatus, out]
  end

  def test_scheduler_sends_ids_only_when_excluding
    make_novel_dir(@novel, NOVELS)
    args, = run_scheduler("ハーメルン")
    assert_equal %w[ids[]=0 ids[]=10], args.grep(/\Aids/)
  end

  def test_scheduler_updates_all_by_default
    make_novel_dir(@novel, NOVELS)
    args, = run_scheduler("")
    assert args.last.end_with?("/api/update")
    assert_empty args.grep(/\Aids/)
  end

  # ids なしの /api/update は「すべて更新」になるので、対象がない・読めないときは依頼しない
  def test_scheduler_sends_nothing_when_no_target_or_unreadable
    make_novel_dir(@novel, NOVELS)
    args, out = run_scheduler("ハーメルン カクヨム 小説家になろう")
    assert_nil args, out
    File.write(File.join(@novel, ".narou", "database.yaml"), "{ broken")
    args, out = run_scheduler("ハーメルン")
    assert_nil args, out
  end
end
