# Orchestrator の設計（Docker と Apple Container の両対応）

作成: 2026-12-16。自前の Orchestrator を Ruby で作り、Docker と Apple Container の両方でテストを動かすための設計。コンテナの操作を 1 つの IF にまとめ、フェイクを相手に開発を進める。

- 位置付け: [local_ci_architecture_atlas.html](./local_ci_architecture_atlas.html) の図 12 の Orchestrator を自前で作る場合の設計。要求と結果のファイルの形式は [file-based-agent-execution-bridge.md](../execution-bridge/file-based-agent-execution-bridge.md) に従う。
- 状態: **段階 4 まで完了**（`ci/orchestrator/`、2026-12-16）。Docker 29.10 と Apple Container 1.8.0 の実物で、契約テストと、PostgreSQL につなぐサンプルのジョブが通った。段階 5（Dispatcher）も完了（[dispatcher-design.md](./dispatcher-design.md)）。

## 用語

| 用語 | 意味 |
| --- | --- |
| Dispatcher | 要求ファイルを受け付け、ジョブの順番・状態・全体の制限時間を管理する部分 |
| Orchestrator | 1 つのジョブを、サービスの起動からテスト・回収・後始末まで進める部分。Dispatcher と同じ Ruby のプログラムに置くが、クラスは分ける |
| コンテナ IF | Orchestrator がコンテナを操作するときに使う、ただ 1 つの窓口（`ContainerRuntime`） |
| 実装 | コンテナ IF の中身。`DockerRuntime`・`AppleRuntime`・`FakeRuntime` の 3 つ |
| フェイク | `FakeRuntime`。メモリ上で状態を持ち、本物らしく振る舞う。コンテナは動かさない |
| 契約テスト | 3 つの実装すべてに流す、同じ内容のテスト |
| テストコンテナ | テストのコマンドを動かすコンテナ。1 ジョブに 1 つ |
| サービスコンテナ | テストが使う DB など。1 ジョブに 0 個以上 |
| プロファイル | 管理者が用意する、ジョブの実行内容の定義。要求ファイルからは名前で選ぶだけにする |

## 決めたこと

| # | 論点 | 決めたこと | 理由 |
| --- | --- | --- | --- |
| O1 | 実装言語 | Ruby | 図 13 の Dispatcher と 1 つにまとめられる |
| O2 | サービスコンテナ | 初期から扱う | 後から足すと、ネットワークと起動待ちで IF が大きく変わる |
| O3 | 対応する製品 | Docker と Apple Container | 差を IF の内側に閉じ込める |
| O4 | 開発の進め方 | フェイクを相手に作り、契約テストで本物と揃える | 実物では起こしにくい失敗を再現でき、テストも速い |
| O5 | 別マシンでの実行 | 初期は対象にしない。Apple Container を別の Mac で動かしたくなったら要件に入れる | 今は要らない。後から足しやすい形だけ守る（「別マシンでの実行に備えて守ること」） |

## 構成

```mermaid
flowchart TD
  D["Dispatcher<br/>受付・順番・状態"] --> O["Orchestrator<br/>1 ジョブの進行"]
  O --> IF["コンテナ IF（ContainerRuntime）"]
  IF --> F["FakeRuntime<br/>メモリ上"]
  IF --> K["DockerRuntime<br/>docker コマンド"]
  IF --> A["AppleRuntime<br/>container コマンド"]
  O --> C["Collector<br/>レポートの解析・成否の判定"]
```

Dagger は自分でコンテナを管理するので、コンテナ IF の下には入れない。使う場合は Orchestrator と並ぶ別の選択肢になる。

### つなぎ目ごとの方式

| つなぎ目 | 方式 |
| --- | --- |
| Agent → Dispatcher | ファイル（`requests/` と `results/`） |
| Dispatcher → Orchestrator → コンテナ IF | 同じ Ruby プロセスの中のメソッド呼び出し |
| コンテナ IF → Docker / Apple Container | コマンドの実行（引数、終了コード、stdout / stderr） |
| テストコンテナ → サービスコンテナ | TCP。接続先は `address` が返す |

### 別マシンでの実行に備えて守ること

初期は実装しない。次の 3 つだけを守り、後から足せるようにする。

1. Dispatcher と Orchestrator の間で渡すのは、JSON にできる値だけにする。Ruby のオブジェクトは渡さない。
2. ホストとコンテナの間のファイルの受け渡しは、`copy_in` / `copy_out` だけで行う。ほかの場所で、ホストのパスがコンテナから見えることを前提にしない。
3. `docker` / `container` コマンドの起動は `command.rb` の 1 か所に集める。

要件になったときの候補は、Docker なら接続先の変更（`DOCKER_HOST=ssh://...`）、Apple Container なら SSH 越しのコマンド実行か、Dispatcher と Orchestrator の間の HTTP 化。どれにするかは、そのときに決める。

## 2 つの製品の差と、IF での扱い

| 差 | Docker | Apple Container | IF での扱い |
| --- | --- | --- | --- |
| 終了を待つ命令 | `docker wait` がある | 見当たらない | 使わない。`exec` の終了コードを使う（下の「実行の方式」） |
| ヘルスチェック | `--health-cmd` がある | `run` のオプションにない | 使わない。Orchestrator が `exec` で確認のコマンドを繰り返す |
| コンテナ名での接続 | ネットワーク内で名前を解決できる | できない（1.1.0 と 1.8.0 で確認） | 名前に頼らない。`address` が返す接続先を環境変数で渡す |
| Mac のフォルダの共有 | Docker Desktop の共有の設定による | `~/Documents` などの配下では拒否された（1.1.0） | bind mount を使わない。`copy_in` / `copy_out` で受け渡す |
| ラベルでの絞り込み | `docker ps --filter` | `list` に絞り込みがない | `list(job_id)` の中で、JSON の一覧から選ぶ |
| 隔離の単位 | 1 つの Linux 仮想マシンを共有 | コンテナごとに仮想マシン | メモリと CPU を必ず指定する。既定値に頼らない |
| `/proc/sys` への書き込み | 通常は不可、特権なら可 | 既定では不可 | 初期は、特権の要るテストを対象にしない |

## 実行の方式

テストコンテナを「何もしないコマンド」で起動しておき、ソースを送り込み、`exec` でテストを動かす。

```mermaid
sequenceDiagram
  participant O as Orchestrator
  participant R as コンテナ IF
  O->>R: create_network(job_id)
  O->>R: start(サービスコンテナ)
  loop 準備ができるか、制限時間まで
    O->>R: exec(確認のコマンド)
  end
  O->>R: start(テストコンテナ、何もしないコマンド)
  O->>R: copy_in(ソースの写し)
  O->>R: exec(テスト、接続先の環境変数、制限時間)
  R-->>O: 終了コード / 時間切れ
  O->>R: copy_out(/results)
  O->>R: cleanup(job_id)
```

`run` でテストを直接動かす方式と比べた。

| 観点 | `exec` の方式（採用） | `run` の方式 |
| --- | --- | --- |
| 終了コード | 両製品とも `exec` から受け取る見込み | Apple Container には `wait` がなく、別の取り方が要る |
| ソースの受け渡し | 起動後にコピーできる | bind mount か、起動前のコピーが要る |
| 失敗時のレポート | コンテナが残っているので取り出せる | 停止したコンテナから取り出す必要がある |
| 欠点 | 途中で Orchestrator が落ちると終了コードを失う。制限時間の後、コンテナごと止める必要がある | — |

終了コードを失ったジョブは、成功とも失敗ともせず `interrupted` で確定する。ソースは写しを送るので、実行中に Agent が編集しても結果は混ざらない。

## コンテナ IF

Orchestrator がしたいことで切る。`docker` のオプションをそのまま写さない。

| 操作 | 内容 | 失敗のとき |
| --- | --- | --- |
| `check` | 製品が使える状態かを確かめる | `RuntimeUnavailable` |
| `image?(image)` | イメージが手元にあるか。**自動では取得しない** | — |
| `create_network(job_id)` | ジョブ専用のネットワークを作る | `StartFailed` |
| `start(spec)` | コンテナを起動し、`handle` を返す | `ImageMissing` / `StartFailed` |
| `address(handle)` | 同じネットワークのコンテナから見た接続先を返す | `StartFailed` |
| `exec(handle, command, timeout:, env:, workdir:, stdout:, stderr:)` | 中でコマンドを動かし、`ExecResult` を返す | 時間切れは例外にせず `ExecResult` で返す |
| `copy_in(handle, from, to)` / `copy_out(handle, from, to)` | フォルダの中身の受け渡し。製品の copy 命令は使わず、`exec` に tar を流す。テスト用のイメージに tar が要る | `CopyFailed` |
| `logs(handle)` | サービスコンテナのログ（調査用） | — |
| `list(job_id)` | そのジョブのコンテナ。引数なしなら、この Orchestrator が作ったものすべて | — |
| `jobs` | コンテナかネットワークが残っているジョブの ID。コンテナを作る前に落ちたジョブも見つけるために要る | — |
| `cleanup(job_id)` | コンテナとネットワークを消す。何度呼んでもよい | 残ったものを返す |

```ruby
ContainerSpec = Data.define(:job_id, :role, :image, :command, :env, :network, :cpus, :memory_mb)
ExecResult    = Data.define(:exit_code, :timed_out, :duration_sec)
```

守ること:

1. **すべての操作に制限時間を付ける。** 製品の側が落ちても呼び出しが戻らないことがある。Dagger の試行では、10 分以上待ち続けた。超えたら `RuntimeUnavailable` にする。
2. **`exec` が時間切れになったら、呼び出し側はコンテナごと止める。** `exec` のコマンドを止めても、中のプロセスが残ることがある。
3. **作ったものには必ずラベルを付ける。** `list` と `cleanup` は、自分のラベルが付いたものだけを対象にする。ほかのコンテナやボリュームには触れない。
4. **引数は配列で渡す。** シェルを通さない。
5. **IF に入れないもの**: レポートの解析、成否の判定、再実行の判断。製品固有の設定は、各実装の中に閉じ込める。

## プロファイル

```yaml
name: rails-test
timeout_sec: 600
test:
  image: myapp-test:local
  command: ["bundle", "exec", "rspec", "--format", "json", "--out", "/results/rspec.json"]
  paths: ["spec/**/*_spec.rb"]   # 指定してよいファイルの形。省くと、すべてのテストだけ
  report: rspec.json        # /results の中のレポート
  cpus: 2
  memory_mb: 2048
  env:
    DATABASE_URL: "postgres://postgres:test@{{services.db.address}}:5432/app_test"
services:
  db:
    image: postgres:16
    cpus: 1
    memory_mb: 512
    env: { POSTGRES_PASSWORD: test, POSTGRES_DB: app_test }
    ready:
      command: ["pg_isready", "-h", "127.0.0.1", "-U", "postgres"]
      timeout_sec: 60
```

- 要求ファイルで指定できるのは、プロファイルの名前と、対象のテストファイルなど型の決まった値だけにする。イメージ・コマンド・環境変数は受け付けない。
- プロファイルは、Agent が編集できる場所に置かない。
- サービスコンテナのデータは残さない。名前付きのボリュームは使わず、ジョブごとに捨てる。
- 依存ライブラリは、テスト用のイメージに入れておく。

## 結果の決め方

| 起きたこと | `status` | `outcome` |
| --- | --- | --- |
| 終了コード 0 で、レポートがあり、1 件以上実行された | `completed` | `passed` |
| 終了コードが 0 以外で、レポートに失敗がある | `completed` | `failed` |
| レポートがない、0 件だった、終了コードとレポートが食い違う | `completed` | `error` |
| イメージがない、起動できない、サービスの準備ができない | `completed` | `error`（種別を診断に書く） |
| 制限時間を超えた | `completed` | `timeout` |
| Orchestrator が途中で落ちた | `interrupted` | なし |

後始末と復旧の決まり:

- 何かを作り始めた後は、どの終わり方でも `cleanup` を呼ぶ。割り込み（Ctrl-C など）で抜けるときも同じ。
- `cleanup` が失敗しても、テストの結果は変えず、診断に残す。残ったものは次の `recover` で消す。
- レポートの回収に失敗しても、終了コードと時間切れは失わない。
- 作り始める前に製品が応答しなければ、`cleanup` を呼ばずに `error` で確定する。ID の重複を確かめられておらず、動いているジョブを消すおそれがあるため。
- `Orchestrator#recover` は、残っているジョブをすべて片付けて `interrupted` の結果を返す。**ほかの Orchestrator が動いていない、起動のときだけ呼ぶ。** Dispatcher は二重に起動しないようにする。
- `recover` が返すジョブには、結果が確定済みで後始末だけ失敗したものも含まれる。Dispatcher は、確定済みの結果を `interrupted` で上書きしない。
- 成果物の保存先は、ジョブごとに空のフォルダにする。空でなければ受け付けない（古いレポートで判定しないため）。

## フェイク

シナリオを渡して、起きることを決める。時計も差し替えて、制限時間のテストで実際には待たない。

| シナリオ | 確かめること |
| --- | --- |
| 成功 / テストの失敗 | 基本の流れと、結果の確定 |
| テストの時間切れ | コンテナを止め、`timeout` で確定する |
| 製品が応答しない | 操作の制限時間で抜け、`error` で確定する |
| イメージがない / 起動に失敗 | テストを始めず、作ったものを消す |
| サービスの準備が遅い / できない | 待つこと、あきらめること |
| レポートがない / 壊れている | 成功にしない |
| `cleanup` の失敗 | 結果を変えず、残ったものを報告する |
| 途中で落ちて再起動 | `list` で残りを見つけ、`interrupted` にして片付ける |

**フェイクに、本物で確かめていない振る舞いを足さない。** 本物との違いが見つかったら、先に契約テストに足し、それからフェイクを直す。

## 契約テスト

| # | 確かめること |
| --- | --- |
| K1 | `exec` が、終了コード 0 と 3 をそのまま返す |
| K2 | stdout と stderr が分かれて、順番どおりに届く |
| K3 | 制限時間を超えると `timed_out` になり、コンテナを止めるとプロセスも消える |
| K4 | `copy_in` したファイルの中身と実行権限が保たれ、`copy_out` で戻せる |
| K5 | `exec` が失敗した後でも `copy_out` できる |
| K6 | `address` の接続先に、同じジョブの別のコンテナから届く |
| K7 | 別のジョブのネットワークのコンテナには届かない |
| K8 | 手元にないイメージで `start` すると `ImageMissing` になり、取得を始めない |
| K9 | `list` が、自分のラベルの付いたものだけを返す |
| K10 | `cleanup` を 2 回呼んでもエラーにならず、ほかのコンテナに触れない |
| K11 | `jobs` が、ネットワークだけが残ったジョブも返す |

フェイクでは毎回流す。Docker と Apple Container では、環境変数で指定したときだけ流す。K7 は製品によって保証できない可能性があるので、結果を見て、契約に残すかを決める。

実物に流すとき（イメージは先に用意しておく）:

```sh
CI_CONTRACT=docker CI_CONTRACT_IMAGE=<手元のイメージ> rake test
CI_CONTRACT=apple  CI_CONTRACT_IMAGE=<手元のイメージ> rake test
```

イメージには `sh`・`sleep`・`tar`・`nc` が要る。

## ファイルの構成

```text
ci/orchestrator/
├── bin/ci-run                    # プロファイルを 1 つ実行する入口
├── lib/ci/
│   ├── orchestrator.rb           # 1 ジョブの進行
│   ├── profile.rb                # プロファイルの読み込みと検証
│   ├── collector.rb              # レポートの解析、結果の確定
│   ├── command.rb                # 制限時間つきの外部コマンド実行
│   └── runtime/
│       ├── fake.rb
│       ├── cli.rb                # docker と apple の共通部分
│       ├── docker.rb
│       └── apple.rb
└── test/
    ├── contract/runtime_contract.rb   # 3 つの実装で共有する
    ├── runtime/{fake,docker,apple}_test.rb
    └── orchestrator_test.rb           # フェイクだけを使う
```

Dispatcher（要求ファイルの監視と順番の管理）は、1 ジョブが通ってから足す。

## 進める順番

| 段階 | 行うこと | 完了の条件 |
| --- | --- | --- |
| 1 | IF、フェイク、Orchestrator の骨組み | フェイクで「DB つきのジョブが成功する」が通る |
| 2 | フェイクの失敗のシナリオを使い、異常時の処理を作り込む | 「フェイク」の表のシナリオがすべて通る |
| 3a | `DockerRuntime` と `AppleRuntime` を書く | 偽のコマンドを相手にしたテストが通る |
| 3b | 実物で動かす | 両方で、PostgreSQL につなぐ 1 ジョブと、K1〜K11 の結果が出る |
| 4 | 段階 3b で分かった差を、IF・フェイク・契約テストに戻す | 3 つの実装が同じ契約テストを通る |
| 5 | Dispatcher をつなぐ | 要求ファイルから `result.json` まで通る |

手元の Docker と Apple Container にはイメージが 1 つもないので、フェイクを先に進める（2026-12-16 に段階 2 と 3 を入れ替えた）。ただし IF が正しいかは、本物 2 つを通すまで分からない。Dispatcher を作る前に、必ず段階 3b を通す。

## 実物で確かめた結果

2026-12-16 に、`postgres:16-alpine` を DB とテスト用の両方に使って確かめた。実装も IF も、直さずに通った（直したのは、停止中のときのエラーの文だけ）。

| 確かめたこと | Docker | Apple Container |
| --- | --- | --- |
| 契約テスト K1〜K11 | すべて通った | すべて通った |
| 成功するジョブ | `passed`、2.4 秒 | `passed`、3.3 秒 |
| 失敗するジョブ | `failed`、終了コード 1 | 同じ |
| 終わらないジョブ（制限 5 秒） | `timeout`、後始末まで 7.4 秒 | `timeout`、後始末まで 11.4 秒 |
| 停止中に実行 | `runtime_unavailable` | 同じ |
| ジョブの後に残ったもの | なし | なし |

段階 3b の前に挙げていた疑問への答え（Apple Container 1.8.0）:

- `exec` は、中のコマンドの終了コードをそのまま返す。
- `exec --interactive` は、バイナリの入出力と入力の終わりを正しく通す。tar の方式で、`~/Documents` 配下のファイルも扱えた。
- コンテナ名の解決はできない（NXDOMAIN）。`address` の方式が要る。
- ジョブごとにネットワークを作って消せる。別のジョブのネットワークには届かない。
- `image inspect` は、イメージがないと終了コード 1 を返す。JSON の形は想定どおり。
- `exec` を時間切れで止めると、中のプロセスも消えていた。Docker では確かめていない。どちらでも `cleanup` でコンテナごと消す。

同じことをもう一度流すには、イメージを用意して `ci/orchestrator/examples/postgres/run.sh docker`（または `apple`）を実行する。

## 確かめていないこと

1. 実際の Rails アプリ。Rails 8.0 の小さなサンプルでは、Docker で確かめた（dispatcher-design.md）。
2. Apple Container での、Orchestrator が途中で落ちた後の `recover` と、ジョブの途中で製品が止まった場合。Docker では確かめた。
3. 複数のジョブの同時実行と、ネットワークの数の上限。
4. 大きなソースの受け渡しにかかる時間。今は `.git` なども含めてフォルダ全体を送る。

## 実装で決めたこと

1. **テストの枠組み**: 次の 2 つを分ける。
   - **Orchestrator 自身のテスト**（`ci/orchestrator/test/`）は **minitest**。契約テストを module にして、3 つの実装のテストで共有する。`rake test` で流す。
   - **Orchestrator が動かす Rails アプリのテスト**は **RSpec**。プロファイルの `test.command` に書き、テストコンテナの中で動く。
2. **最初に動かす対象**: PostgreSQL につなぐだけの小さなサンプル（`ci/orchestrator/examples/postgres/`）。
3. **レポートの形式**: Rails アプリのテストが出す、RSpec の JSON だけに対応する。JUnit XML などは、必要になったら `collector.rb` に足す。
