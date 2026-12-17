# Dispatcher の設計

作成: 2026-12-16。Agent が置いた要求ファイルを受け付け、[Orchestrator](./orchestrator-design.md) に 1 件ずつ実行させ、結果をファイルで返す部分の設計。

- 位置付け: [orchestrator-design.md](./orchestrator-design.md) の段階 5。ファイルの形式と役割の分け方は [file-based-agent-execution-bridge.md](../execution-bridge/file-based-agent-execution-bridge.md)（以下「元の設計書」）に従い、決まっていなかった点をここで決める。元の設計書の Runner は、この文書の Dispatcher と Orchestrator を合わせたものにあたる。
- 状態: **段階 5d まで完了**（2026-12-17）。Docker と Apple Container の実物と、Rails 8.0 のサンプルで確かめた。使い方は「使い方」の節。

## 用語

| 用語 | 意味 |
| --- | --- |
| Agent | コードを編集し、テストを要求する AI Agent |
| 管理者 | Dispatcher を起動し、プロファイルと設定を用意する人 |
| 対象プロジェクト | テストするソースコードのフォルダ。Agent が編集する |
| 共有フォルダ | Agent と Dispatcher がファイルをやり取りする場所（`.agent-bridge/`） |
| 内部フォルダ | Dispatcher だけが使う場所。受付の記録、確定した結果、ソースの写しを置く |
| 受付 | 要求ファイルを検査し、内容を内部フォルダに写して、順番を決めること |
| 確定 | ジョブの結果を内部フォルダに書き、以後変えないこと |
| 公開 | 確定した結果を共有フォルダに写すこと |

## 決めたこと

| # | 論点 | 決めたこと | 理由 |
| --- | --- | --- | --- |
| D1 | プロセスの形 | 1 つの Ruby のプロセス。Orchestrator を同じプロセスの中で呼ぶ | 別マシンは対象外（Orchestrator の O5） |
| D2 | 同時に動かすジョブ | 1 件ずつ、受け付けた順 | DB やメモリの取り合いを避ける。元の設計書の Phase 1 と同じ |
| D3 | 要求の見つけ方 | 1 秒ごとにフォルダを調べる | ファイル監視の通知は取りこぼすことがある。1 秒の遅れは問題にならない |
| D4 | 正しい記録の場所 | 内部フォルダ。共有フォルダは写し | Agent が共有フォルダを書き換えても、記録が壊れない |
| D5 | 二重起動の防止 | Mac の利用者ごとに 1 つのロック。`bin/ci-run` も同じロックを取る | `recover` は、この仕組みが作ったコンテナをすべて消すため（下の「二重起動の防止」） |
| D6 | ソースの渡し方 | ジョブの開始時に内部フォルダへ写しを作り、それを Orchestrator に渡す | 実行中の編集が混ざらない。送る量も減らせる |
| D7 | 途中で落ちたジョブ | `interrupted` で確定し、自動では再実行しない | 再実行するかは Agent が新しい ID で決める |

## 全体の流れ

```mermaid
flowchart TD
  A["Agent"] -- "requests/ID.json" --> S["共有フォルダ"]
  S --> R["受付<br/>検査して内部フォルダに写す"]
  R --> Q["順番待ち"]
  Q --> P["ソースの写しを作る"]
  P --> O["Orchestrator#run"]
  O --> K["確定<br/>内部フォルダ"]
  K -- "公開" --> S
  R -. "不正な要求は rejected で確定" .-> K
```

## フォルダ

```text
<対象プロジェクト>/.agent-bridge/     共有フォルダ
├── capabilities.json                 使えるプロファイルと範囲（起動時に書く）
├── health.json                       Dispatcher の状態（5 秒ごとに書く）
├── requests/ID.json                  Agent が書く
├── run.json                          合図。Agent が更新すると、Dispatcher が ID を付けて 1 回実行する
├── latest.json                       合図で始めたジョブの、最新の状態と結果
└── results/ID/
    ├── state.json                    進み具合
    ├── result.json                   確定した結果
    └── artifacts/                    stdout.log、stderr.log、レポート

<内部フォルダ>/                       ~/Library/Application Support/ci-orchestrator/
├── lock                              二重起動の防止
├── config.yml                        管理者が書く設定
├── profiles/                         管理者が書くプロファイル
├── trigger.json                      最後に受け付けた合図
└── jobs/ID/
    ├── request.json                  受け付けた要求と受付番号
    ├── running                       実行を始めた印
    ├── published                     共有フォルダに写し終えた印
    ├── source/                       ソースの写し（終わったら消す）
    ├── artifacts/                    Orchestrator の保存先
    └── result.json                   確定した結果
```

共有フォルダは、対象プロジェクトの `.gitignore` に入れる。

ジョブの状態は、内部フォルダにあるファイルだけで決まる。別の一覧は持たない。

| `result.json` | `running` | 状態 |
| --- | --- | --- |
| ある | — | 確定済み |
| ない | ある | 実行中。Dispatcher の起動時にこの状態なら、途中で落ちたジョブ |
| ない | ない | 順番待ち |

## 要求

```json
{
  "protocol_version": 1,
  "id": "job-001",
  "action": "test",
  "profile": "rails-test",
  "scope": { "type": "files", "paths": ["spec/models/order_spec.rb"] }
}
```

`scope` は `{"type": "all"}` か、`files` で 1 件以上のパスを指定する。元の設計書の例は 1 件だけ（`file` と `path`）だが、失敗したテストだけをまとめて流し直せるように複数にした。

### 検査

| 確かめること | 合わないとき |
| --- | --- |
| ファイル名が `ID.json` で、ID が英小文字・数字・`-`・`_` の 40 文字以内 | 無視して、Dispatcher のログに書く（結果を返す場所を決められない） |
| 通常のファイルで（リンクでない）、64 KB 以下 | `rejected` |
| JSON として読め、知らない項目がない。中の `id` がファイル名と同じ | `rejected`（書きかけの扱いは下） |
| `profile` が `capabilities.json` にある | `rejected` |
| `paths` が相対パスで、`..` を含まず、`-` で始まらず、プロファイルの決めた形（例 `spec/**/*_spec.rb`）に合い、200 件以下 | `rejected` |
| 順番待ちが 20 件未満 | `rejected`（`queue_full`） |

`-` で始まるパスを断るのは、テストのコマンドのオプションとして読まれるのを防ぐため。

### 書きかけの要求

Agent は、別の名前で書いてから改名するのが望ましい。ただし、改名できず、書き込みしかできない Agent もある。そのため、JSON として読めないファイルはすぐに断らず、**大きさと更新時刻が 3 秒変わらなければ**、壊れた要求として `rejected` にする。

### 同じ ID の要求

- 受け付けた後の要求ファイルの変更は見ない。実行するのは、内部フォルダに写した内容。
- 同じ ID は二度と実行しない。`result.json` に受け付けた要求をそのまま載せ、Agent が自分の要求と比べられるようにする。

## ソースの写し

1. 対象プロジェクトから、設定の除外の一覧に当たらないものを `jobs/ID/source/` に写す。リンクはたどらず、リンクのまま写す。
2. 写したファイルのパス・実行権限・内容から、ハッシュ値を計算する。
3. 写し終わった後に、元のファイルの大きさと更新時刻が写す前と同じかを確かめる。違えば 1 回だけやり直し、それでも違えば `consistency` を `changed` にして実行する。
4. 結果の `source` に、ハッシュ値と `consistency` を載せる。

除外の一覧は次の既定に、管理者が `config.yml` の `excludes` で足す。既定を外すことはできない。既定は、どの深さでも `.git`・`.agent-bridge`・`node_modules`・`.env*`・`.DS_Store`、直下だけ `.claude/worktrees`・`vendor/bundle`・`log`・`tmp`・`storage`・`coverage`・`config/master.key`・`config/credentials/*.key`。大きなものと秘密の値を、テストコンテナに渡さないため。

**`git` コマンドで一覧を作る方法はとらない。** 対象プロジェクトの `.git/config` は Agent が書き換えられ、`git ls-files` でも、設定（`core.fsmonitor`）に書かれたコマンドがホスト側で動くことがある。

## 結果

Orchestrator の結果に、次を足して確定する。

```json
{
  "protocol_version": 1,
  "id": "job-001",
  "status": "completed",
  "outcome": "failed",
  "exit_code": 1,
  "duration_sec": 12.4,
  "request": { "...": "受け付けた要求" },
  "source": { "fingerprint": "sha256:...", "consistency": "verified" },
  "counts": { "examples": 42, "failures": 1, "pending": 0 },
  "diagnostics": [
    { "kind": "test_failure", "test": "Order total adds tax", "file": "spec/models/order_spec.rb", "line": 42, "message": "expected: 1000 ..." }
  ],
  "diagnostics_truncated": false,
  "artifacts": ["artifacts/stdout.log", "artifacts/stderr.log", "artifacts/rspec.json"]
}
```

- `status` は `completed`・`rejected`・`interrupted`。`completed` 以外では `outcome` を `null` にする。
- `diagnostics` に載せる失敗したテストは 20 件、1 件の `message` は 2,000 文字まで。超えたら `diagnostics_truncated` を `true` にする。失敗したテスト以外の診断は、件数を減らさない。
- `line` は、そのテストのファイルの中で実際に失敗した行。分からなければ、テストの定義の行。
- `counts` は、レポートが読めなければ `null`。
- 構文エラーなどでテストを読み込めなかったときは、`outcome` を `error`、診断を `load_error` とし、RSpec の出した文を載せる。
- `artifacts/` に写すのは通常のファイルだけで、リンクは写さない。1 ジョブの合計は 20 MB・200 件までで、小さいものから選ぶ。写さなかったものは、診断（`artifacts_omitted`）に書く。

### 書く順番

1. 内部フォルダに `result.json` を書く（確定）
2. 共有フォルダに `artifacts/` を写す
3. 共有フォルダに `result.json` を書く
4. 共有フォルダの `state.json` を更新する

どのファイルも、同じフォルダに別の名前で書いてから改名する。Agent は **`results/ID/result.json` があることだけ**を、終わった印として使う。`state.json` は目安。

写し終えたら、内部フォルダに `published` を置く。1 の後で落ちた場合や、公開に失敗した場合は、次の起動と 60 秒ごとの確認で 2 からやり直す。確定した結果は変えない。

## 起動と終了

### 起動

1. ロックを取る。取れなければ終わる。
2. 設定とプロファイルを読む。1 つでも誤りがあれば、理由を出して終わる。
3. `Orchestrator#recover` を呼び、残ったコンテナを片付ける。
4. 内部フォルダを調べる。
   - 実行中のまま残ったジョブは `interrupted` で確定する
   - 確定済みで公開していないものは公開する
   - 順番待ちは、受付番号の順に続ける
5. `capabilities.json` を書き、受付を始める。

`interrupted` にするかどうかは 4 の内部フォルダの記録で決め、3 の戻り値は後始末の診断にだけ使う。コンテナが残っていても、結果が確定済みのジョブがあるため。

### 終了

`SIGTERM` と `SIGINT` を受けたら、新しいジョブを始めない。実行中のジョブは止めて後始末をし、`interrupted` で確定する。順番待ちは残し、次の起動で続ける。

### 製品が止まっているとき

ジョブを始める前に、Docker か Apple Container が使えるかを確かめる。使えなければ、**ジョブを失敗にせず順番待ちのままにし**、`health.json` に理由を書いて、10 秒ごとに確かめ直す。管理者が起動し忘れただけで、たまった要求がすべて失敗になるのを防ぐため。実行の途中で止まった場合は `error` で確定し、残ったコンテナは次のジョブの前に片付ける。

### 二重起動の防止

`recover` は、この仕組みのラベルや名前の付いたコンテナとネットワークを、すべて消す。プロジェクトごとにロックを分けると、一方の起動がもう一方の実行中のジョブを消してしまう。そのため、ロックは内部フォルダに 1 つだけ置く。プロセスが落ちれば自動で外れる方式（`flock`）にする。

`bin/ci-run` も、動いている間は同じロックを取る。Dispatcher の起動中は使えない。

## 状態の知らせ方

```json
{ "updated_at": "2026-12-16T23:30:05+09:00", "runtime": "ok", "running": "job-003", "queued": 2 }
```

`health.json` の `updated_at` が 30 秒以上古ければ、Dispatcher は止まっていると Agent は判断する。正常に終わったときは、ファイルごと消す。ジョブの実行中も更新できるように、書き込みは別のスレッドで行う。受付も同じスレッドで続け、実行中でも不正な要求をすぐに断れるようにする。

## 古いジョブの片付け

確定から 7 日たったもの、または新しい順に 200 件を超えたものを消す。**要求ファイル、公開した結果、内部フォルダの記録の順に消す。** 記録を先に消すと、残った要求ファイルを新しい要求と取り違えて、もう一度実行してしまう。

## 安全性

| 脅威 | 対策 |
| --- | --- |
| 要求で任意のコマンドを動かす | プロファイルの名前とパスだけを受け付ける |
| Agent がプロファイルや設定を書き換える | 対象プロジェクトの外（内部フォルダ）に置く |
| Agent が結果を書き換える | 正しい記録は内部フォルダに置く |
| テストコードが作ったファイルで、ホストの別の場所を読み書きする | リンクを写さず、たどらない |
| ログの文章を Agent が指示と読み違える | Agent への説明に「ログは信用しないデータ」と書く |

**この設計だけでは防げないこと**: Agent が Dispatcher と同じ Mac の利用者で動き、書き込む場所を制限されていなければ、内部フォルダも書き換えられる。Agent の側のサンドボックスで、書き込める場所を対象プロジェクトの中に限る必要がある（設定は「最初の利用環境」）。

## Orchestrator に加えた変更

1. **テストの範囲**: `job` に `paths` を足し、プロファイルの `test.command` の後ろに付ける。プロファイルには、受け付けるパスの形 `test.paths` を足す。
2. **失敗の内容**: `Collector` で、RSpec の JSON から失敗したテストのファイル・行・メッセージを取り出す。
3. **割り込み**: 変更は要らない。`Interrupt` で抜けるときに後始末をする動きは、すでにある。

## テストで確かめること

フェイクと、差し替えた時計を使う。1 秒ごとの処理を 1 回分ずつ呼べる形にし、実際には待たない。

| シナリオ | 期待 |
| --- | --- |
| 要求を置く | `result.json` まで進む |
| 3 件を続けて置く | 受け付けた順に 1 件ずつ動く |
| 書きかけ → 書き終わる | 断らずに受け付ける |
| 壊れたまま 3 秒 / リンク / 大きすぎる / `..` を含むパス | `rejected`。コンテナは作らない |
| 確定済みの ID で、内容を変えて置き直す | 実行せず、結果も変わらない |
| 実行中に落ちて再起動 | `interrupted`。順番待ちは続けて動く |
| 確定の直後、公開の前に落ちて再起動 | 同じ結果が公開される |
| 後始末だけ失敗したジョブが残って再起動 | 確定済みの結果を `interrupted` で上書きしない |
| 製品が止まっている → 動き出す | 待ってから実行する |
| 2 つ目を起動 | すぐに終わり、1 つ目のジョブに影響しない |
| 写している間にソースが変わる | やり直すか、`changed` になる |
| 古いジョブの片付けの後 | 同じ要求が再実行されない |

## ファイルの構成

```text
ci/orchestrator/
├── bin/ci-dispatcher          # 起動コマンド
└── lib/ci/
    ├── config.rb              # 設定とプロファイルの読み込み
    ├── artifacts.rb           # 公開する成果物の選び方
    ├── dispatcher.rb          # 起動、1 回分の処理、終了
    ├── request.rb             # 読み込みと検査
    ├── trigger.rb             # 合図のファイル（run.json）
    ├── job_store.rb           # 内部フォルダの記録と状態
    ├── publisher.rb           # 共有フォルダへの書き込み
    ├── source_snapshot.rb     # ソースの写しとハッシュ値
    └── instance_lock.rb       # 二重起動の防止
```

## 使い方

内部フォルダ `~/Library/Application Support/ci-orchestrator/` に、`config.yml` と `profiles/<名前>.yml` を置く。場所は変えられない（ロックを 1 つにするため）。

```yaml
# config.yml
project_dir: /path/to/rails-app   # 対象プロジェクト（絶対パス）
runtime: docker                   # docker か apple
excludes: []                      # 既定に足す除外。"/" で始めると直下だけ
default_profile: rails-test       # 合図のファイルで省いたときに使う。プロファイルが 1 つなら省ける
```

`ci/orchestrator/bin/ci-dispatcher` で起動し、Ctrl-C で止める。設定やプロファイルを変えたら、起動し直す。

ファイルを指定した要求（`scope` が `files`）を受け付けるには、プロファイルの `test` に `paths: ["spec/**/*_spec.rb"]` のように、指定してよいパスの形を書く。書いていなければ `rejected` にする。パスは `test.command` の末尾に付くので、`command` は、後ろにファイル名を並べられる形にする。

## 進める順番

| 段階 | 行うこと | 完了の条件 |
| --- | --- | --- |
| 5a | 要求 1 件が、受付から公開まで通る骨組み | フェイクで「要求を置く」「3 件を続けて置く」が通る |
| 5b | 検査、再起動、片付け、製品の停止 | 上の表がすべて通る |
| 5c | テストの範囲と失敗の内容（Orchestrator の変更） | 指定したファイルだけが動き、失敗の行が結果に出る |
| 5d | 実物で通す | Docker で、要求ファイルから結果まで通る。途中で強制終了した後の復旧も確かめる |

## 実物で確かめた結果

2026-12-17 に、Docker 29.10、Ruby 3.3、Rails 8.0.5.2、RSpec 3.13、PostgreSQL 16 で確かめた。対象プロジェクトは `ci/orchestrator/examples/rails/app/` の写し。

| 確かめたこと | 結果 |
| --- | --- |
| すべてのテスト、ファイルを指定したテスト | 4 件と 2 件が `passed`。どちらも 3.4 秒 |
| 失敗するテスト | `failed`。失敗した行とメッセージが取れた（テストの中の補助メソッドで起きた例外も） |
| 構文エラー、存在しないファイル | `error` と `load_error` |
| 実行中に `kill -9` し、起動し直す | そのジョブは `interrupted`。残ったコンテナが消え、順番待ちのジョブは `passed` |
| 実行中に `SIGTERM` | 約 1 秒で `interrupted` にして終了。コンテナは残らない |
| Docker の停止中に要求を置く | 待ち続け、Docker が動き出してから `passed` |
| 実行中に Docker が止まる | `error`（`runtime_unavailable`）。残ったコンテナは次のジョブの前に消えた |

### Apple Container

2026-12-17 に、Apple Container 1.8.0 でも同じことを確かめた。Dispatcher もプロファイルも、`config.yml` の `runtime: apple` のほかは変えていない。

| 確かめたこと | 結果 |
| --- | --- |
| 合図（`run.json`）ですべてのテスト、ファイルを指定したテスト | `passed`。どちらも 4.5 秒（Docker は 3.4 秒） |
| 失敗するテスト、存在しないファイル | `failed` と行番号、`load_error`。Docker と同じ |
| 実行中に `kill -9` し、起動し直す | Docker と同じ。残ったコンテナとネットワークも消えた |
| 実行中に `SIGTERM` | 約 1 秒で終了。何も残らない |
| 停止中に要求を置く | 待ち続け、動き出してから `passed` |
| 実行中に製品が止まる | `error`。残ったコンテナは次のジョブの前に消えた。診断の先頭は `report_missing` で、`runtime_unavailable` は 2 番目に出る（Docker では先頭が `runtime_unavailable`） |

テスト用イメージは、Docker で作ったものをダウンロードせずに渡せる。

```sh
docker save --platform linux/arm64 rails-sample-test:local -o rails.tar
container image load -i rails.tar
```

**まだ確かめていないこと**: 導入環境の Claude Code からの利用、実際の Rails アプリ。

## 初期は作らないもの

- 実行中のジョブの取り消し。制限時間で必ず終わるので、後で足す。
- 複数の対象プロジェクトと、ジョブの同時実行。
- Agent を自動で呼び戻す仕組み（元の設計書の Orchestrator。この文書の Orchestrator とは別のもの）。

## 最初の利用環境

2026-12-16 に決めた。

### Agent: Claude Code

公式ドキュメント（2026-12-16 に確認）によると、書き込みの制限は 2 つに分かれていて、**両方の設定が要る**。

| 書き込みの経路 | 制限するもの | 設定すること |
| --- | --- | --- |
| Bash などのシェルのコマンド | サンドボックス。既定は無効。有効にすると、書けるのは起動したフォルダと専用の一時フォルダだけ | `sandbox.enabled` を `true`。サンドボックスの外での再実行を禁じるため、`sandbox.allowUnsandboxedCommands` を `false` |
| Edit・Write などの組み込みの道具 | 権限のルール。サンドボックスは効かない | `permissions.blockWritesOutsideWorkingDirectories` を `true` |

- フックとローカルの MCP サーバーは、サンドボックスの外で動く。
- 公式ドキュメントは、このサンドボックスを「セキュリティの境界ではない」としている。**誤って書き換えるのを防ぐもの**と考え、悪意のあるコードを Agent に扱わせるなら、Agent 自体をコンテナか仮想マシンで動かす。
- 対象プロジェクトのフォルダで Claude Code を起動すれば、共有フォルダは書ける範囲に入る。
- 設定が効くことは、2026-12-17 に確かめた。
- `run.json` と `latest.json` の決まり、Claude への手順書、設定の案は [claude-code-integration-design.md](./claude-code-integration-design.md)。

### 対象プロジェクト: Ruby 3.3 / Rails 8.0

| | サポートの終わり（endoflife.date、2026-12-16 に確認） |
| --- | --- |
| Rails 8.0 | **2026-11-07 に終了済み** |
| Rails 8.1 | 2027-10-10 |
| Ruby 3.3 | 2027-03-31 |

- CI の作りは Rails の版に左右されない。版が関係するのはテスト用のイメージとプロファイルだけ。
- テスト用のイメージは Ruby 3.3 を元に、`Gemfile.lock` の gem を入れて作る。Orchestrator を動かす Ruby（4.0）とは別のもの。
- `config/master.key` を渡さないので、テストで暗号化した credentials を読むなら、テスト専用の値を別に用意する。

## 決めること

1. **実際の対象プロジェクトの場所と、使う DB**（PostgreSQL・MySQL・SQLite）、ほかに要るサービス（Redis など）。テスト用のイメージとプロファイルが決まる。サンプル（`ci/orchestrator/examples/rails/`）を元に作れる。
