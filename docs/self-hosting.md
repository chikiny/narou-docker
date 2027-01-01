# 自宅サーバーへの導入手順書（Cloudflare Tunnel）

自宅の Ubuntu サーバー（`ssh ubuntu`）で Narou.rb を動かし、Cloudflare で取得したドメインから WEB UI を開けるようにする手順です。

- [1. 初回手順](#1-初回手順): はじめて導入するときに上から順に行います。
- [2. ふだんの運用](#2-ふだんの運用): 更新・ログ・EPUB の受け取り。
- [3. 再構築手順](#3-再構築手順): サーバーの入れ直しや買い替えで、環境を立ち上げ直すときに行います。

ドメインは `y2privateserver.link`、このアプリの公開 URL は `https://novelmanager.y2privateserver.link/` とします（サブドメインは好みで変えてかまいません）。

## 0. 全体像

```
ブラウザ ──HTTPS──> Cloudflare ──(トンネル)──> 自宅サーバー
                                                ├─ cloudflared コンテナ
                                                ├─ narou コンテナ（WEB UI :33000 / WebSocket :33001）
                                                ├─ epub-sorter コンテナ（EPUB の振り分け）
                                                └─ scheduler コンテナ（毎日の自動更新）

~/narou_rb/
├── narou-docker/     このリポジトリ（.env もここ）
├── novel/            小説フォルダ（Mac の /Users/chikiny/convert_mobi/narou/novel を移したもの）
└── convert_output/   変換した EPUB の置き場 → 04_epub/（連載中）か 05_epub_end/（完結・凍結）へ
```

- 事実: Cloudflare Tunnel は、サーバー側の `cloudflared` が Cloudflare へ外向きに接続する仕組みなので、ルーターのポート開放や固定 IP は要りません（[Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/)）。
- 事実: `cloudflared` は `docker-compose.yml` の `cloudflared` サービスとして動かし、`tunnel` プロファイルを付けたときだけ起動します。
- 事実: Narou.rb の WEB UI は画面（33000）とは別に、進捗表示用の WebSocket（33001）を使います。トンネル経由（https・ポート指定なし）で開いたときは、Fork 版の Narou.rb が `wss://<ホスト>/ws/` に接続するので、トンネル側で `/ws` を 33001 に振り分けます（[1-7](#1-7-ドメインをアプリにつなぐpublished-application)）。
- 事実: 小説データはホストの `~/narou_rb/novel` に直接置かれます（Docker ボリュームではありません）。サーバーの `/home/chikiny` は既存の Samba で共有されているので、Mac から `~/narou_rb/convert_output` の EPUB を取り出せます。

## 1. 初回手順

### 1-1. 前提の確認

サーバーには Docker と Docker Compose が入っている前提です（`solt_calculation` の [1-2](https://github.com/chikiny/solt_calculation/blob/master/docs/self-hosting.md) で導入済み）。

```sh
ssh ubuntu
docker compose version
id    # uid=1000(chikiny) gid=1000(chikiny) であることを確認（違えば .env の PUID / PGID を合わせる）
```

### 1-2. リポジトリを取ってくる

```sh
ssh ubuntu
mkdir -p ~/narou_rb/novel ~/narou_rb/convert_output
git clone https://github.com/chikiny/narou-docker.git ~/narou_rb/narou-docker
cd ~/narou_rb/narou-docker
cp .env.example .env
chmod 600 .env
vim .env     # NOVEL_DIR / CONVERT_OUTPUT_DIR を確認（既定は ~/narou_rb/novel と ~/narou_rb/convert_output）
```

### 1-3. Mac から小説フォルダを移す

二重に更新しないよう、Mac 側の narou（WEB UI や定期実行）を止めてから行います。

```sh
# Mac で実行
# Mac で、このリポジトリを clone した場所から実行する（転送先は空であること）
python3 scripts/migrate-novel.py /Users/chikiny/convert_mobi/narou/novel ubuntu narou_rb/novel
```

- 事実: `migrate-novel.py` は、rsync での転送 → サーバーでファイル名を NFC に揃える（`scripts/nfc-filenames.py`）→ 名前が長すぎて rsync が作れなかったファイルを NFC 名で個別に転送 → 両側のファイル一覧の照合、を順に行います。最後に `不足 0 / 余分 0` と出れば完了です。

- 事実: Mac で作られたファイル名には、濁点などが分解された NFD 形式のものが混ざっています（2026-10-05 時点で約 13.6 万件中 約 3.5 万件。「小説データ」フォルダ自体も NFD）。macOS は正規化の違いを無視して開けますが、Linux はバイト列で比べるので、narou の管理データ（NFC）からフォルダを見つけられず、別のフォルダを作ってしまいます。転送後に必ず NFC に揃えてください。
- 事実: NFD は濁点 1 文字ぶん長くなるため、長い作品名では Linux（ext4）のファイル名の上限 255 バイトを超え、rsync では作れないものがあります（2026-10-05 時点で 5 件）。NFC にすると収まります。
- 事実: 揃えた後の転送先に rsync し直すと NFD 名のファイルが別に作られてしまうので、やり直すときは転送先を空にしてから `migrate-novel.py` を実行してください。

- 事実: 小説フォルダは約 10 GB あります（2026-10-04 時点）。
- 事実: `narou` コンテナは起動時に、小説フォルダの設定のうち環境に依存する値だけを書き換えます。
  - `.narousetting/global_setting.yaml`: `aozoraepub3dir` → `/aozoraepub3`（`server-port: 33000`、`server-bind: 0.0.0.0` も保証）
  - `.narou/local_setting.yaml`: `convert.copy-to` → `/convert_output`
  
  書き換えたときはログに `[init] ...` と出ます。Mac 側の元フォルダは変更されません。
- 事実: 小説フォルダの `webnovel/syosetu.org.yaml`（ハーメルンの作者名の上書き、`version: 1.2`）は、Fork 版 3.9.4 の同梱版（`version: 1.3`）に同じ内容を取り込んだので不要です。残しておくと、上書き側の `version` が同梱版より小さいため読み込まれず、update のたびに `/novel/webnovel/syosetu.org.yaml の内容が古いため読み込みをスキップしました` という ERROR が出ます（更新自体は同梱版の設定で続きます。2026-11-08 確認）。移したあとは削除するか、`.yaml` 以外の名前に変えてください（例: `syosetu.org.yaml.bak-v1.2`）。

### 1-4. LAN 内で動かして確認する

```sh
ssh ubuntu
cd ~/narou_rb/narou-docker
docker compose up -d --build     # 初回は OpenSSL・boko・gem のビルドで時間がかかります
docker compose ps
docker compose logs narou --tail 30
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:33000/   # 200 なら OK
```

Mac のブラウザから確認したいときは、`.env` の `NAROU_BIND_ADDR` をサーバーの LAN IP（例: `192.168.0.36`）にして `docker compose up -d` し直し、`http://192.168.0.36:33000/` を開きます。

### 1-5. WEB UI にパスワードを設定する

トンネルで公開する前に、WEB UI の **環境設定 > 詳細設定 > サーバ** で Digest 認証（`server-digest-auth.*`）を設定します。

- 事実: 設定したら `.env` の `NAROU_WEB_USER` / `NAROU_WEB_PASSWORD` にも同じものを入れ、`docker compose up -d` で `scheduler` に反映させてください（自動更新の依頼に使います）。
- 事実: Narou.rb の Digest 認証がかかるのは画面（33000）だけで、WebSocket（33001）にはかかりません。外部公開するときは [1-8](#1-8推奨自分だけが開けるようにするcloudflare-access) の Cloudflare Access でホスト全体を守ってください。

### 1-6. トンネルを作り、トークンを控える

出典: [Create a tunnel (dashboard)](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/get-started/create-remote-tunnel/)

1. Cloudflare ダッシュボードで **Networking** > **Tunnels** を開き、**Create a tunnel** を押す。
2. トンネル名（例: `home-narou`）を入れて **Create Tunnel**。
3. 接続方法で **Docker** を選び、表示されたコマンドの `--token` の後ろ（`eyJ` で始まる文字列）だけをコピーする。**表示されたコマンドは実行しない**。
4. サーバーの `~/narou_rb/narou-docker/.env` の `TUNNEL_TOKEN=` に貼り付けて保存する。
5. 起動する。

   ```sh
   cd ~/narou_rb/narou-docker
   docker compose --profile tunnel up -d
   docker compose --profile tunnel logs cloudflared --tail 20   # "Registered tunnel connection" が出れば接続済み
   ```

- 事実: リポジトリは公開されているので、`.env` は絶対にコミットしないでください（`.gitignore` で除外済み）。
- 推測: `solt_calculation` とは別のトンネルにしておくと、片方を止めたりトークンを作り直したりしても、もう片方に影響しません。

### 1-7. ドメインをアプリにつなぐ（Published application）

**Networking** > **Tunnels** で作ったトンネルを選び、**Routes** タブの **Add route** > **Published application** で次の 2 つを追加します。**`/ws` の行が上**（先に評価される）になるようにしてください。

| 順 | Subdomain | Domain | Path | Service URL |
| --- | --- | --- | --- | --- |
| 1 | `novelmanager` | `y2privateserver.link` | `^/ws` | `http://narou:33001` |
| 2 | `novelmanager` | `y2privateserver.link` | （空欄） | `http://narou:33000` |

- 事実: Service URL は `cloudflared` コンテナから見た場所なので、サービス名 `narou` で指定します。
- 事実: Cloudflare Tunnel は WebSocket をそのまま中継します。
- 未確認: ダッシュボードでのルートの並び順の変え方。並び順が逆だと `/ws` も 33000 に行き、WEB UI のコンソール（進捗表示）が動きません。

### 1-8.（推奨）自分だけが開けるようにする（Cloudflare Access）

出典: [Self-hosted public application](https://developers.cloudflare.com/cloudflare-one/access-controls/applications/http-apps/self-hosted-public-app/)

`solt_calculation` の [1-7](https://github.com/chikiny/solt_calculation/blob/master/docs/self-hosting.md) と同じ手順で、`novelmanager.y2privateserver.link` に Access のアプリケーションを作り、Include の **Emails** に自分のメールアドレスだけを入れます。One-time PIN の設定は済んでいるので追加不要です。

### 1-9. 外から確認する

1. 外出先（またはモバイル回線）のブラウザで `https://novelmanager.y2privateserver.link/` を開く。
2. 小説の一覧が出て、画面下のコンソールに「更新」などの進捗が流れることを確認する（WebSocket が通っている確認）。

## 2. ふだんの運用

### EPUB を受け取る

- `epub-sorter` は `~/narou_rb/convert_output` 直下の EPUB を見張り、書き込みが 15 秒（`EPUB_SETTLE_SECONDS`）止まったら作品の状態で振り分けます。
  - `04_epub/`: 連載中で、凍結していない作品
  - `05_epub_end/`: 完結した作品、または凍結した作品
- 作品は narou と同じ命名規則でファイル名から特定します（分割された `書名_2.epub` なども同じ作品）。行き先の同名ファイルは上書きし、反対側のフォルダにある同じ作品の EPUB（本体と `_2`・`_3` などの分割ファイル）を消します。完結や凍結で状態が変わったあとに変換し直すと、古いほうのフォルダから消えます。
- 作品が特定できない EPUB（一致する作品がない、または 2 つ以上ある）は `convert_output` 直下に残り、ファイルが更新されるまで再試行しません。理由は `docker compose logs epub-sorter` の「振り分けできません」の行で確認できます。名前に改行やタブを含む EPUB も同じく直下に残ります。
- narou が管理ファイルを保存している最中に判定した場合などは、その回は何も動かさず、次の回（次のイベントか 10 分ごとの見直し）にやり直します（ログは「作品の判定に失敗しました」「判定できませんでした」）。
- 小説フォルダは読み取り専用でマウントしています（`epub-sorter` は小説データを書き換えません）。
- Mac からは Samba 共有の `narou_rb/convert_output` に EPUB が見えます。
- `convert_output` 直下に残っている EPUB を、いますぐ振り分け直す:

  ```sh
  docker compose exec epub-sorter epub-sorter.sh --once
  ```

  対象は直下にある EPUB だけです（常駐している `epub-sorter` が再試行しないと決めたものも含めて、もう一度判定します）。常駐している `epub-sorter` が動いたままで実行してかまいません。
- すでに `04_epub/`・`05_epub_end/` に入っている EPUB は、`--once` でも動きません。凍結を切り替えた作品を反対側へ移すには、narou でその作品を変換し直します。新しい EPUB が直下に置かれて新しい側へ移り、古い側のものは消えます。
- `kfx-watcher` から切り替えるときは、残った古いコンテナを消すため `docker compose --profile tunnel up -d --remove-orphans` で起動し直します。

### 自動更新

- `scheduler` が毎日 `NAROU_UPDATE_TIMES`（既定 `05:00`）に WEB UI へ「すべて更新」を依頼します。進捗は WEB UI のコンソールに出ます。
- 今すぐ依頼する: `docker compose exec scheduler narou-scheduler.sh --now`
- 毎日 `NAROU_FULL_UPDATE_TIME`（既定 `03:30`）に「毎日の処理」をします。キューが空になるのを待ってから凍結済みも含めて更新し（WEB UI の「凍結済みも更新」と同じ）、終わったらサイト上の最終投稿日で凍結を見直します。
  - 最終投稿が `NAROU_FREEZE_AFTER_DAYS`（既定 30）日以内の凍結中の作品は凍結を解除し、それより前の凍結されていない作品は凍結します。完結かどうかは見ません。最終投稿日の無い作品と、この更新で確認できなかった作品（403 などで失敗したもの）は触りません。
  - 凍結すると epub-sorter はその作品の EPUB を `05_epub_end/` に振り分けます。
  - 毎日の処理の間に来た毎時の更新は飛ばします（ログに回数が出ます）。
  - 今すぐ行う: `docker compose exec scheduler narou-scheduler.sh --daily-now`（終わるまで戻りません）
- `NAROU_UPDATE_EXCLUDE_SITES`（既定は空）にサイト名を書くと、どちらの更新でもそのサイトの作品を外します（例: `"ハーメルン"`。空白区切りで複数可）。403 が続くサイトへのアクセスを止めるときに使います。`.env` を変えたら `docker compose up -d --no-deps scheduler` で反映します。WEB UI から手で更新した分は外れません。

### アプリを新しい版に更新する

```sh
ssh ubuntu
cd ~/narou_rb/narou-docker
git pull
docker compose --profile tunnel build --no-cache narou   # Fork の release ブランチを取り直す
docker compose --profile tunnel up -d
```

- 事実: `--no-cache` を付けないと、Docker のキャッシュにより Fork の新しいコミットが入りません。

### 状態とログを見る

```sh
docker compose --profile tunnel ps
docker compose --profile tunnel logs --tail 50
docker compose exec narou narou list     # narou の CLI も使えます
```

## 3. 再構築手順

Cloudflare 側（ドメイン・トンネル・公開ルート・Access）は残っているので、作り直すのはサーバー側だけです。

1. 古いサーバーが動くなら、小説フォルダをサーバーの外へ退避する（例: Mac で `rsync -a ubuntu:narou_rb/novel/ ./novel-backup/`）。
2. 新しいサーバーに Docker を入れる。
3. [1-2](#1-2-リポジトリを取ってくる) を行い、`.env` に `TUNNEL_TOKEN` を入れる（トークンは Tunnels の **Overview** > **Add a replica** で再表示できる）。
4. 退避した小説フォルダを `~/narou_rb/novel` に戻す。
5. `docker compose --profile tunnel up -d --build`。
6. [1-9](#1-9-外から確認する) で確認する。古いサーバーの `cloudflared` は止めてから手放す。

## 確認済みのこと・未確認のこと

- 確認済み（Mac の Docker Desktop、linux/amd64 イメージで実施）: [test-report.md](test-report.md) を参照。
- 未確認: 実際の Cloudflare アカウントでのトンネル接続、公開ルート（`/ws` の振り分け）、Access のログイン。
