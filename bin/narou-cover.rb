#!/usr/bin/env ruby
# frozen_string_literal: true

# 作品のフォルダに、題名だけを書いた表紙（cover.jpg）を作る。narou は作品のフォルダの cover.jpg を表紙にする。
# Kindle の一覧で作品を見分けやすくするため、題名から【】と副題を除き、白地に黒の太字で大きく書く。
# 作ったことは作品のフォルダの .cover-title（表紙に書いた題名）で覚える。作り直しの依頼（/api/convert）は narou-scheduler.sh が行う。
#
# 使い方: narou-cover.rb [--novel-dir DIR] [--dry-run] [--magick CMD] [--font PATH]
#   DIR        narou の小説フォルダ（.narou があるフォルダ）。既定は /novel
#   --dry-run  作らずに、作る予定のものだけを出力する
#
# 判断（作品ごと）:
#   - 作品のフォルダがない → 飛ばす
#   - cover.* があって .cover-title がない → 人が置いた表紙なので触らない
#   - .cover-title がない、または表紙の題名が変わった、または cover.jpg がない → 作る
#
# 出力: 作った（作る予定の）作品を 1 行 1 件、ID の昇順、タブ区切り: <ID>\t<表紙の題名>
# 終了コード: 0 = 出力どおり（作れなかった作品は標準エラーに出し、次の回にやり直す）。2 = 小説フォルダではない。3 = 管理ファイルが読めない

require "optparse"
require "open3"
require "yaml"

# LANG がなくても題名を UTF-8 として読み書きする
Encoding.default_external = Encoding::UTF_8

module NarouCover
  WIDTH = 1600
  HEIGHT = 2560
  # 文字は真ん中の枠に収める。上下を大きくあけるのは、一覧の「NEW」の帯や、枠の形の違いで上下が切れても文字にかからないため
  BOX_W = 1120
  BOX_H = 1400
  MAX_POINTSIZE = 220
  MIN_POINTSIZE = 40
  LINE_HEIGHT = 1.4
  # 行の頭に来てはいけない文字（前の行の末尾に付ける）
  NO_LINE_START = "、。，．・：；？！ー）」』】〉》〕…‥ゃゅょっャュョッぁぃぅぇぉァィゥェォ!?)]}:;,.".chars.freeze
  COVER_NAMES = %w[cover.jpg cover.png cover.jpeg].freeze
  MARKER = ".cover-title"
  # 表紙の作りを変えたら上げる（.cover-title の 1 行目。違えば全作品で作り直す）
  LAYOUT_VERSION = "2"

  module_function

  # 宣伝・旧題の括弧（（…）は中身が宣伝・旧題のときだけ。（わたし）のような題名の一部は残す）
  NOTICE = /旧題|完結|web版|書籍化|コミカライズ|発売|アニメ化/i

  # 表紙に書く題名: 【…】《…》と宣伝・旧題の（…）を除き、最初の ～ 〜 ~ _ から後ろ（副題）を除く。空になれば、除く前の題名に戻す
  def cover_title(title)
    title = title.to_s.strip
    no_brackets = title.gsub(/【[^】]*】|《[^》]*》/, "")
                       .gsub(/（[^）]*）|\([^)]*\)/) { |m| m.match?(NOTICE) ? "" : m }
                       .gsub(/[ 　]+/, " ").strip
    main = close_brackets(no_brackets.sub(/[～〜~_].*\z/m, "").strip)
    return main unless main.empty?
    no_brackets.delete("～〜~_").strip.then { |s| s.empty? ? title : s }
  end

  PAIRS = { "『" => "』", "「" => "」", "（" => "）", "(" => ")" }.freeze

  # 副題を切ったせいで閉じていない括弧（『題名～副題』 → 『題名）の開きを除く
  def close_brackets(text)
    PAIRS.reduce(text) do |t, (open, close)|
      (t.count(open) - t.count(close)).times.reduce(t) { |s, _| s.sub(open, "") }
    end.strip
  end

  # 全角を 1、半角を 0.6 とした文字の幅
  def units(str)
    str.each_char.sum { |c| c.ord < 0x2E80 || (0xFF61..0xFF9F).cover?(c.ord) ? 0.6 : 1.0 }
  end

  def wrap(text, max_units)
    lines = []
    cur = +""
    text.scan(/#{ASCII_WORD}|\s+|./m).each do |tok|
      if tok.match?(/\A\s+\z/)
        cur << " " unless cur.empty?
        next
      end
      if units(cur + tok) <= max_units || cur.strip.empty? && units(tok) <= max_units
        cur << tok
      elsif tok.size == 1 && NO_LINE_START.include?(tok) && !cur.strip.empty?
        cur << tok # 1 文字だけはみ出してでも前の行に付ける
      elsif units(tok) > max_units
        tok.each_char do |c|
          if units(cur + c) > max_units && !cur.strip.empty?
            lines << cur.strip
            cur = +""
          end
          cur << c
        end
      else
        lines << cur.strip unless cur.strip.empty?
        cur = +tok
      end
    end
    lines << cur.strip unless cur.strip.empty?
    lines
  end

  ASCII_WORD = /[A-Za-z0-9][A-Za-z0-9'’:.\-!?&]*/

  # 枠に収まる最大の文字の大きさと、行の分け方。英単語は途中で切らない大きさにする。
  # 最後の行が 1〜2 文字だけになる大きさは避ける（そろえても直らなければ、1 段小さくする）
  def layout(text)
    first_fit = nil
    longest_word = text.scan(ASCII_WORD).map { |w| units(w) }.max || 0
    MAX_POINTSIZE.step(MIN_POINTSIZE, -10) do |pt|
      max_units = BOX_W / pt.to_f
      next if longest_word > max_units
      lines = wrap(text, max_units)
      next unless lines.size * pt * LINE_HEIGHT <= BOX_H
      lines = balance(text, lines, max_units)
      first_fit ||= [pt, lines]
      return [pt, lines] if lines.size < 2 || lines.last.size >= 3
    end
    first_fit || [MIN_POINTSIZE, wrap(text, BOX_W / MIN_POINTSIZE.to_f)]
  end

  # 同じ行数のまま各行の長さをそろえる（最後の行が 1〜2 文字だけにならないように）
  def balance(text, lines, max_units)
    return lines if lines.size < 2
    target = units(text) / lines.size
    target.step(max_units, 0.5) do |w|
      even = wrap(text, w)
      return even if even.size == lines.size
    end
    lines
  end

  # ImageMagick の label: は % と \ を解釈し、先頭の @ をファイル名として読むので、そのまま書かれるようにする
  def escape_label(text)
    text.gsub("\\") { "\\\\" }.gsub("%", "%%").sub(/\A@/) { "\\@" }
  end

  def render(magick, font, title, path)
    pt, lines = layout(title)
    tmp = "#{path}.tmp"
    cmd = [magick, "-background", "white", "-fill", "black", "-font", font, "-pointsize", pt.to_s,
           "-interline-spacing", (pt * (LINE_HEIGHT - 1)).round.to_s, "-gravity", "center",
           "label:#{escape_label(lines.join("\n"))}", "-extent", "#{WIDTH}x#{HEIGHT}", "-quality", "85", "jpg:#{tmp}"]
    out, st = Open3.capture2e(*cmd)
    unless st.success? && File.exist?(tmp)
      File.delete(tmp) if File.exist?(tmp)
      raise out.strip.empty? ? "ImageMagick が失敗しました" : out.strip
    end
    File.rename(tmp, path)
  end

  def marker_text(title) = "#{LAYOUT_VERSION}\n#{title}"

  def main(argv)
    novel_dir = "/novel"
    dry_run = false
    magick = "magick"
    font = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"
    OptionParser.new do |opt|
      opt.on("--novel-dir DIR") { |v| novel_dir = v }
      opt.on("--dry-run") { dry_run = true }
      opt.on("--magick CMD") { |v| magick = v }
      opt.on("--font PATH") { |v| font = v }
    end.parse!(argv)

    narou_dir = File.join(novel_dir, ".narou")
    unless File.directory?(narou_dir)
      warn "[cover] #{narou_dir} がありません（narou の小説フォルダを指定してください）"
      return 2
    end
    begin
      database = YAML.unsafe_load(File.read(File.join(narou_dir, "database.yaml")))
      raise "database.yaml の形が違います" unless database.is_a?(Hash)
    rescue StandardError, Psych::Exception => e
      warn "[cover] 管理ファイルを読めませんでした: #{e.message}（あとでやり直します）"
      return 3
    end

    database.values.select { |d| d.is_a?(Hash) }.sort_by { |d| d["id"].to_i }.each do |data|
      dir = File.join(novel_dir, "小説データ", data["sitename"].to_s, data["file_title"].to_s)
      next unless File.directory?(dir)
      title = cover_title(data["title"])
      marker = File.join(dir, MARKER)
      has_marker = File.exist?(marker)
      next if !has_marker && COVER_NAMES.any? { |n| File.exist?(File.join(dir, n)) }
      next if has_marker && File.read(marker) == marker_text(title) && File.exist?(File.join(dir, "cover.jpg"))
      unless dry_run
        begin
          render(magick, font, title, File.join(dir, "cover.jpg"))
          File.write(marker, marker_text(title))
        rescue StandardError => e
          warn "[cover] 表紙を作れませんでした: ID:#{data["id"]} #{title}: #{e.message}"
          next
        end
      end
      puts "#{data["id"]}\t#{title.tr("\t\n", "  ")}"
    end
    0
  end
end

exit NarouCover.main(ARGV) if $PROGRAM_NAME == __FILE__
