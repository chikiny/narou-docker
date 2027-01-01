#!/usr/bin/env ruby
# frozen_string_literal: true

# 指定したサイトの作品を除いた、更新する作品の ID を出力する。
# 更新の依頼は narou-scheduler.sh が WEB UI の API で行う。ここでは小説フォルダを読むだけで書き込まない。
#
# 使い方: narou-update-targets.rb --exclude-sites "サイト名 ..." [--include-frozen] [--novel-dir DIR]
#   サイト名は database.yaml の sitename（WEB UI の「掲載」の表示）。空白区切りで複数可
#   --include-frozen  凍結中の作品も出力する（既定は出力しない）
#
# 出力: 1 行 1 件の ID、昇順。除いた件数は標準エラーに出す
#
# 終了コード: 0 = 出力どおり。2 = 小説フォルダではない。3 = 管理ファイルが読めない（何も出力しない。あとでやり直す）

require "optparse"
require "yaml"

novel_dir = "/novel"
exclude = []
include_frozen = false
OptionParser.new do |opt|
  opt.on("--novel-dir DIR") { |v| novel_dir = v }
  opt.on("--exclude-sites NAMES") { |v| exclude = v.dup.force_encoding("UTF-8").split }
  opt.on("--include-frozen") { include_frozen = true }
end.parse!(ARGV)

narou_dir = File.join(File.expand_path(novel_dir), ".narou")
unless File.directory?(narou_dir)
  warn "#{narou_dir} がありません（narou の小説フォルダを指定してください）"
  exit 2
end

begin
  load_yaml = ->(path) { YAML.unsafe_load(File.read(path, encoding: "UTF-8")) }
  database = load_yaml.call(File.join(narou_dir, "database.yaml"))
  freeze_path = File.join(narou_dir, "freeze.yaml")
  frozen = File.exist?(freeze_path) ? (load_yaml.call(freeze_path) || {}) : {}
  raise "database.yaml の形が違います" unless database.is_a?(Hash)
  raise "freeze.yaml の形が違います" unless frozen.is_a?(Hash)
rescue StandardError, Psych::Exception => e
  warn "管理ファイルを読めませんでした: #{e.message}"
  exit 3
end

novels = database.values.grep(Hash)
excluded, targets = novels.partition { |n| exclude.include?(n["sitename"]) }
exclude.each do |site|
  count = excluded.count { |n| n["sitename"] == site }
  warn(count.zero? ? "#{site} の作品はありません（サイト名を確かめてください）" : "#{site} の #{count} 作品を更新から外します")
end
targets = targets.reject { |n| frozen[n["id"]] } unless include_frozen
puts targets.map { |n| n["id"].to_i }.sort
