# 題名だけの表紙 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 作品のフォルダに題名だけの `cover.jpg` を作り、narou に作り直させる。

**Architecture:** `bin/narou-cover.rb` が管理ファイルを読んで表紙を作り、作った作品の ID を出す。scheduler が更新のあと（キューが空になってから）これを動かし、出た ID を `/api/convert` に渡す（凍結の見直しと同じ分担）。

**Tech Stack:** Ruby（minitest）、ImageMagick、Noto Sans CJK、bash

**Spec:** `docs/superpowers/specs/2026-12-06-title-cover-design.md`

## Global Constraints

- 画像は 1600×2560 の JPEG、白地に黒、Noto Sans CJK Bold、中央寄せ。
- 【】と副題（最初の `～`・`〜`・`~`・`_` から後ろ）を除く。空になれば元の題名。
- 人が置いた表紙（`cover.*` があって `.cover-title` がない）は触らない。
- 変換は WEB UI の API 経由だけ。
- 作品のフォルダ: `/novel/小説データ/<sitename>/<file_title>/`。

## Review Focus

1. 作品のフォルダがない（削除途中など）→ 飛ばす（テストあり）。
2. 題名に `"` や `\` や `%` `@` が入る → ImageMagick の `caption:` にそのまま渡すと解釈されるので、文字列はファイル（`caption:@file`）で渡す（テストで `%` 入りの題名を作る）。
3. 管理ファイルが保存中で読めない → 終了コード 3、何も作らない（scheduler が次の回にやり直す）。
4. 画像の生成に失敗 → その作品は飛ばして `.cover-title` を書かない（次の回にやり直す）。標準エラーに出す。
5. 短い題名で文字が巨大になる → 文字の大きさに上限（300pt）。

---

### Task 1: `bin/narou-cover.rb`

**Files:** Create `bin/narou-cover.rb`、`test/narou_cover_test.rb`

**Interfaces:**
- `narou-cover.rb [--novel-dir DIR] [--dry-run] [--magick CMD]` → 標準出力に `<ID>\t<表紙の題名>`（作った・作り直した作品、ID 昇順）。終了コード 0 / 2（小説フォルダでない）/ 3（管理ファイルが読めない）。
- `--magick` はテストで偽のコマンドを渡すため（既定 `magick`）。

- [ ] テスト: 題名の整形（【】が前・中・後ろ、副題の 4 種の区切り、全部【】なら元のまま）／`.cover-title` がなければ作る／同じなら作らない／題名が変わったら作り直す／`cover.png` だけあれば触らない／フォルダがなければ飛ばす／`--dry-run` は書かない／生成が失敗したら `.cover-title` を書かない
- [ ] 失敗を確認 → 実装 → イメージの中で `ruby test/narou_cover_test.rb` が通る
- [ ] コミット

### Task 2: イメージと scheduler

**Files:** Modify `Dockerfile`（`fonts-noto-cjk`）、`docker-compose.yml`（scheduler の `/novel` を書き込み可に。理由をコメント）、`bin/narou-scheduler.sh`（`cover_job`: キューが空になるのを待つ → `narou-cover.rb` → ID を `ids[]=` で `/api/convert`）、README

- [ ] `cover_job` を毎時の更新と毎日の処理のあとに呼ぶ。`--cover-now` で 1 回だけ動かせるようにする
- [ ] `bash -n`、既存テストが通る
- [ ] コミット、PR

### Task 3: サーバーで確かめる（マージ後）

- [ ] 作り直し、`--dry-run` で全作品の題名を見る → 2〜3 作品で表紙を作り、変換した EPUB の表紙を見る → 全作品へ
