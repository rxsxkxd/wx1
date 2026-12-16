# Dagger の試行の記録（Docker と Apple Container）

試行日: 2026-12-16。Dagger Engine を Docker と Apple Container の上でそれぞれ動かし、ローカル CI に要る 4 点（実行と標準出力、キャッシュ、ファイルの export、失敗時の扱い）を確かめた記録。全体の構成は [local_ci_architecture_atlas.html](./local_ci_architecture_atlas.html) の図 04・10。

- 確かめた範囲: alpine の上で動かす模擬テスト（シェルスクリプト）だけ。module は作らず、`dagger core` から直接呼んだ。
- 確かめていないこと: RSpec などの実際のテスト、DB などのサービスコンテナ、module（Go / TypeScript など）。

## 用語

| 用語 | 意味 |
| --- | --- |
| Dagger CLI | Mac の上で直接動く `dagger` コマンド |
| Dagger Engine | Linux のコンテナとして動き、テストを実行するプログラム |
| 土台 | Dagger Engine のコンテナを動かすもの。ここでは Docker か Apple Container |
| 模擬テスト | 5 秒待ってから `/results/report.json` を書き出すシェルスクリプト `src/test.sh` |

## 環境

| 項目 | 値 |
| --- | --- |
| Mac | macOS 26.7.3、arm64 |
| Dagger CLI / Dagger Engine | 0.21.12 |
| Docker | Docker Desktop、29.10.1 |
| Apple Container | 1.7.1 |
| 取得量 | Dagger CLI 約 21 MB、Dagger Engine のイメージ 約 376 MB（圧縮時。Docker での展開後は約 1 GB）。Apple Container では初期化用のイメージ 約 66 MB も取得された |

## 1. Dagger CLI を用意する

Homebrew では入れず、作業用のフォルダに置いた。

```sh
B=https://dl.dagger.io/dagger/releases/0.21.12
F=dagger_v0.21.12_darwin_arm64.tar.gz
curl -sSfL -o "$F" "$B/$F"
curl -sSfL -o sums "$B/checksums.txt"
grep " $F" sums | shasum -a 256 -c -
tar xzf "$F"
./dagger version
```

以下では、このフォルダを `PATH` に入れ、次の環境変数を設定している。

```sh
export DO_NOT_TRACK=1      # 利用統計を送らない
export DAGGER_NO_NAG=1     # Dagger Cloud の案内を出さない
export NO_COLOR=1
```

## 2. Dagger Engine を起動する

### Docker の場合

Docker Desktop を起動しておけば、最初の `dagger` の実行で CLI がイメージを取得し、Dagger Engine を自動で起動する。特権（privileged）コンテナとして動く。

```sh
open -a Docker
```

### Apple Container の場合

自動の起動は失敗したので、手動で起動して接続先を指定する。

```sh
container system start --disable-kernel-install   # カーネルが導入済みの場合

container run --name dagger-engine-manual -d --cap-add ALL --read-only-path NONE \
  --cpus 4 --memory 4G registry.dagger.io/engine:v0.21.12 --debug

export _EXPERIMENTAL_DAGGER_RUNNER_HOST=container+apple://dagger-engine-manual
```

起動したかは、ログに `running server on /run/dagger/engine.sock` が出ることで確かめた。

```sh
container list -a
container logs dagger-engine-manual
```

`--read-only-path` と `_EXPERIMENTAL_DAGGER_RUNNER_HOST` は、どちらも experimental の扱いなので、版が変わると動かなくなるおそれがある。

#### 失敗した方法（自動の起動）

```sh
export _EXPERIMENTAL_DAGGER_RUNNER_HOST=image+apple://registry.dagger.io/engine:v0.21.12
```

CLI が作ったコンテナには `--read-only-path NONE` が付かず、Dagger Engine が次のエラーで終了した。CLI はエラーを返さず、10 分以上たっても接続を待ち続けた。

```text
failed to enable forwarding: open /proc/sys/net/ipv4/ip_forward: read-only file system
```

## 3. 動作を確かめる

```sh
dagger --progress plain core container from --address alpine:3.22 \
  with-exec --args uname,-a stdout
```

Linux のカーネルの情報が標準出力に出た。

## 4. 模擬テストを実行する

### 準備

`src/test.sh` を作る。`src/FAIL` があると、失敗して終了コード 3 を返す。

```sh
mkdir -p src
cat > src/test.sh <<'EOF'
#!/bin/sh
echo "running tests at $(date +%s%N)"
sleep 5
mkdir -p /results
if [ -f /src/FAIL ]; then echo '{"outcome":"failed"}' > /results/report.json; echo "1 failed" >&2; exit 3; fi
echo '{"outcome":"passed"}' > /results/report.json; echo ok
EOF
```

以下のコマンドに共通する部分を関数にしておく。

```sh
d() {
  dagger --progress plain core container from --address alpine:3.22 \
    with-directory --path /src --source ./src "$@"
}
```

### 成功するとき

```sh
# 標準出力を受け取る。もう一度実行するとキャッシュが使われる
d with-exec --args sh,/src/test.sh stdout

# レポートを Mac 側に取り出す
d with-exec --args sh,/src/test.sh directory --path /results export --path ./out-ok
```

### 失敗するとき

```sh
touch src/FAIL

# 既定: dagger が終了コード 3 で終わり、レポートは取り出せない
d with-exec --args sh,/src/test.sh directory --path /results export --path ./out-fail

# --expect ANY: レポートを取り出せる。dagger の終了コードは 0 になる
d with-exec --args sh,/src/test.sh --expect ANY directory --path /results export --path ./out-any

# 模擬テストの終了コードを取り出す（標準出力に 3 が出る）
d with-exec --args sh,/src/test.sh --expect ANY exit-code

# 標準エラーを取り出す（Docker でだけ確かめた）
d with-exec --args sh,/src/test.sh --expect ANY stderr
```

## 結果

時間は 1 回ずつの計測なので、Docker と Apple Container の差は誤差の範囲と見る。

| 確かめたこと | Docker | Apple Container |
| --- | --- | --- |
| Dagger Engine の起動 | CLI が自動で起動 | 手動で起動 |
| 模擬テスト（初回） | 7 秒 | 6 秒 |
| キャッシュが効いたとき | 1〜2 秒 | 2 秒 |
| ソースの変更後 | 6 秒（再実行された） | 7 秒（再実行された） |
| レポートの export | 成功 | 成功 |
| 失敗時（既定） | 終了コード 3、レポートなし | 同じ |
| 失敗時（`--expect ANY`） | 終了コード 0、レポートあり | 同じ |

## ローカル CI の設計への影響

1. **失敗時もレポートを回収するには `--expect ANY` が要る。** `dagger` の終了コードは 0 になるので、Dispatcher は `exit-code` の値かレポートで成否を判定する。
2. **Dispatcher のタイムアウトは必須。** Dagger Engine が落ちても、CLI が終わらないことがある。
3. **入力が同じなら、テストは再実行されない。** 2 回目の出力は時刻まで同じだった。繰り返し実行したいときは、毎回変わる値を入力に混ぜるなどの工夫が要る（未検証）。
4. **Dagger Engine には強い権限が要る。** Docker では特権コンテナ、Apple Container では `--cap-add ALL` と読み取り専用の解除になる。Agent が書いたコードを動かすときの隔離は、別に検討する。

## 5. 片付け

```sh
# Docker（-v でキャッシュのボリュームも消す）
docker rm -f -v dagger-engine-v0.21.12
docker rmi registry.dagger.io/engine:v0.21.12

# Apple Container
container stop dagger-engine-manual
container rm dagger-engine-manual
container image rm registry.dagger.io/engine:v0.21.12
container system stop
```

片付けの後も、ディスクの空きは試す前の量まで戻らなかった（9.9 GB → 5.6 GB）。Apple Container のデータの増加が約 230 MB で、残りの内訳は確かめていない。

## サンプル

| ファイル | 内容 |
| --- | --- |
| [samples/dagger/src/test.sh](./samples/dagger/src/test.sh) | 模擬テスト |
| [samples/dagger/start-engine-apple.sh](./samples/dagger/start-engine-apple.sh) | Apple Container の上で Dagger Engine を起動するスクリプト |
| [samples/apple-container/network-appnet.json](./samples/apple-container/network-appnet.json) | Apple Container が保存するネットワークの定義の例（この試行とは別に作ったもの） |
| [samples/apple-container/volume-pgdata.json](./samples/apple-container/volume-pgdata.json) | Apple Container が保存するボリュームの定義の例（同上）。`<app-root>` は `~/Library/Application Support/com.apple.container` |

JSON は形式の参考用の複製で、読み込ませて使うものではない。
