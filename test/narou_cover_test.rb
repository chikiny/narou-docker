# frozen_string_literal: true

# bin/narou-cover.rb のテスト。実行方法は test_helper.rb の冒頭を参照（このテストは narou gem を使わないので、手元の ruby でも動く）。

require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

COVER = File.expand_path("../bin/narou-cover.rb", __dir__)
load COVER unless defined?(NarouCover)

class NarouCoverTitleTest < Minitest::Test
  def t(s) = NarouCover.cover_title(s)

  def test_removes_brackets_anywhere
    assert_equal "たのしい異世界ハクスラ生活、あるいは超紳士的英雄譚", t("【二巻１月２５日】たのしい異世界ハクスラ生活、あるいは超紳士的英雄譚")
    assert_equal "路地裏で拾った女の子がバッドエンド後の乙女ゲームのヒロインだった件", t("【書籍化】路地裏で拾った女の子がバッドエンド後の乙女ゲームのヒロインだった件【コミカライズ】")
    assert_equal "TS転生して 最強", t("TS転生して【完結】 最強")
    assert_equal "清楚系で売っていた底辺配信者", t("清楚系で売っていた底辺配信者 《書籍化＆コミカライズ、書籍１巻8/29より発売開始！》")
    assert_equal "押してダメならぶっとばせ！", t("押してダメならぶっとばせ！（旧題：バッドエンド多めの魔装ハーレム物）")
    assert_equal "聖女様", t("聖女様（ web版 ）")
    assert_equal "私（わたし）の外伝（外伝）", t("私（わたし）の外伝（外伝）")
  end

  def test_removes_subtitle_after_first_separator
    assert_equal "アンチだらけの元最強プロゲーマー、ダンジョン配信でも永久コンボでハメ殺す",
                 t("アンチだらけの元最強プロゲーマー、ダンジョン配信でも永久コンボでハメ殺す ～国民的アイドルの妹と夕飯を食べたいだけなのに～")
    assert_equal "おっさん底辺治癒士と愛娘の辺境ライフ", t("おっさん底辺治癒士と愛娘の辺境ライフ　_中年男が回復スキルに覚醒して、英雄へ成り上がる_")
    assert_equal "TSエルフさんの酒飲み配信", t("TSエルフさんの酒飲み配信〜たくさん飲むからって〜")
    assert_equal "A", t("A ~sub~")
    assert_equal "聖女を庇って呪われた元騎士", t("『聖女を庇って呪われた元騎士～剣を振っていたら～』")
    assert_equal "『鬼滅』の世界", t("『鬼滅』の世界～副題～")
    assert_equal "ブラック魔道具師ギルドを追放された私、王宮魔術師として拾われる",
                 t("ブラック魔道具師ギルドを追放された私、王宮魔術師として拾われる　～ホワイトな宮廷で～【Web版】")
  end

  def test_falls_back_when_nothing_left
    assert_equal "前奏曲", t("～前奏曲～")
    assert_equal "【完結】", t("【完結】")
    assert_equal "CROSS", t("CROSS")
  end
end

class NarouCoverLayoutTest < Minitest::Test
  def test_short_title_uses_max_size_on_one_line
    pt, lines = NarouCover.layout("CROSS")
    assert_equal NarouCover::MAX_POINTSIZE, pt
    assert_equal ["CROSS"], lines
  end

  def test_long_title_wraps_within_the_box
    text = "アンチだらけの元最強プロゲーマー、ダンジョン配信でも永久コンボでハメ殺す"
    pt, lines = NarouCover.layout(text)
    assert_equal text, lines.join
    assert lines.size > 1
    lines.each { |l| assert NarouCover.units(l) * pt <= NarouCover::BOX_W + pt, l }
    assert lines.size * pt * NarouCover::LINE_HEIGHT <= NarouCover::BOX_H
  end

  def test_last_line_is_not_a_lone_character
    t = "お嬢様系底辺ダンジョン配信者、配信切り忘れに気づかず同業者をボコってしまう"
    _, lines = NarouCover.layout(t)
    assert_equal t, lines.join
    assert lines.last.size >= 3, lines.inspect
  end

  def test_does_not_start_a_line_with_closing_punctuation
    _, lines = NarouCover.layout("あいうえおかきくけこさしすせそたちつてと、なにぬねの。" * 3)
    lines.drop(1).each { |l| refute_match(/\A[、。）」』！？ー]/, l) }
  end

  def test_keeps_ascii_words_together
    _, lines = NarouCover.layout("Re:Monster from the Abyss of Darkness and Light forever")
    assert lines.size > 1
    assert_equal "Re:Monster from the Abyss of Darkness and Light forever", lines.join(" ")
  end

  def test_escapes_magick_text
    assert_equal "100%% \\\\n", NarouCover.escape_label("100% \\n")
    assert_equal "\\@file", NarouCover.escape_label("@file")
  end
end

class NarouCoverRunTest < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("narou-cover")
    @novel = File.join(@tmp, "novel")
    # 偽の magick: 最後の引数（出力先）に引数を書く。FAIL_TITLE を含む題名なら失敗する
    @magick = File.join(@tmp, "fake-magick")
    File.write(@magick, <<~SH)
      #!/bin/bash
      for a in "$@"; do [[ "$a" == label:*失敗* ]] && exit 1; done
      out="${@: -1}"; out="${out#jpg:}"
      printf '%s\\n' "$@" > "$out"
    SH
    FileUtils.chmod(0o755, @magick)
  end

  def teardown
    FileUtils.rm_rf(@tmp)
  end

  def novels(list, folders: true)
    FileUtils.mkdir_p(File.join(@novel, ".narou"))
    db = {}
    list.each do |id, title|
      db[id] = { "id" => id, "title" => title, "file_title" => "n#{id} #{title}", "sitename" => "小説家になろう" }
      FileUtils.mkdir_p(folder(id, title)) if folders
    end
    File.write(File.join(@novel, ".narou", "database.yaml"), db.to_yaml)
  end

  def folder(id, title) = File.join(@novel, "小説データ", "小説家になろう", "n#{id} #{title}")

  def run_cover(*args)
    Open3.capture3("ruby", COVER, "--novel-dir", @novel, "--magick", @magick, *args).then { |o, e, st| [o.force_encoding("UTF-8"), e.force_encoding("UTF-8"), st] }
  end

  def test_creates_cover_and_marker_then_skips_until_title_changes
    novels([[0, "【書籍化】題名～副題～"], [1, "CROSS"]])
    out, err, st = run_cover
    assert st.success?, err
    assert_equal "0\t題名\n1\tCROSS\n", out
    assert File.exist?(File.join(folder(0, "【書籍化】題名～副題～"), "cover.jpg"))
    assert_equal "#{NarouCover::LAYOUT_VERSION}\n題名", File.read(File.join(folder(0, "【書籍化】題名～副題～"), ".cover-title"))

    out, = run_cover
    assert_equal "", out

    File.write(File.join(folder(1, "CROSS"), ".cover-title"), "#{NarouCover::LAYOUT_VERSION}\n古い題名")
    out, = run_cover
    assert_equal "1\tCROSS\n", out

    # 表紙の作りが変わったら（1 行目の版が違えば）作り直す。版のない古い記録も作り直す
    File.write(File.join(folder(1, "CROSS"), ".cover-title"), "CROSS")
    out, = run_cover
    assert_equal "1\tCROSS\n", out
  end

  def test_leaves_a_cover_someone_else_put
    novels([[0, "題名"]])
    File.write(File.join(folder(0, "題名"), "cover.png"), "x")
    out, = run_cover
    assert_equal "", out
    refute File.exist?(File.join(folder(0, "題名"), "cover.jpg"))
  end

  def test_skips_missing_folders_and_dry_run_writes_nothing
    novels([[0, "題名"]], folders: false)
    out, _, st = run_cover
    assert st.success?
    assert_equal "", out

    novels([[1, "別の題名"]])
    out, = run_cover("--dry-run")
    assert_equal "1\t別の題名\n", out
    refute File.exist?(File.join(folder(1, "別の題名"), "cover.jpg"))
    refute File.exist?(File.join(folder(1, "別の題名"), ".cover-title"))
  end

  def test_failed_render_leaves_no_marker
    novels([[0, "失敗する題名"], [1, "成功する題名"]])
    out, err, st = run_cover
    assert st.success?
    assert_equal "1\t成功する題名\n", out
    assert_match(/失敗する題名/, err)
    refute File.exist?(File.join(folder(0, "失敗する題名"), ".cover-title"))
    refute File.exist?(File.join(folder(0, "失敗する題名"), "cover.jpg"))
  end

  def test_exit_codes
    _, _, st = Open3.capture3("ruby", COVER, "--novel-dir", @tmp)
    assert_equal 2, st.exitstatus
    FileUtils.mkdir_p(File.join(@novel, ".narou"))
    File.write(File.join(@novel, ".narou", "database.yaml"), "{ broken")
    _, _, st = run_cover
    assert_equal 3, st.exitstatus
  end
end
