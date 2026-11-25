# ステップ 2.5: 利用者の IP のヘッダーを整える関数（CloudFront Functions）

> 位置付け: B. CloudFront → EC2 への移行の、ステップ 2 とステップ 3 の間に置く**オプション**のステップ。[apache22-origin.md の案 1](./apache22-origin.md#提案-廃止までのつなぎとして2-つの案から選ぶ)（CloudFront Functions でヘッダーを整える）を選んだときに行う。案 2（中継用のインスタンス）を選んだなら行わない。前は [ステップ 2: CloudFront のルーティング](./step2-cloudfront.md)、次は [ステップ 3: DNS の切り替え](./step3-dns-switch.md)。全体は [README](./README.md#ステップの流れ)。
>
> 確かめた範囲: CloudFront Functions の仕様と、CloudFormation のリソースの形は AWS のドキュメントと照らし合わせた（2026-11-25）。定義は `cfn-lint` まで確かめた（2026-11-25）。**AWS のコマンドは実行しておらず、関数も実際の CloudFront では試していない**。関数でヘッダーを消せること、関数の後に CloudFront が `X-Forwarded-For` をどう扱うかは、ドキュメントに書かれておらず、確認 2.5 で確かめる（[確かめていないこと](#確かめていないこと)）。**CDK の定義はまだない**（YAML だけ）。`app.example.com`・`dxxxx.cloudfront.net` は例で、`<...>` は環境に合わせて置き換える。
>
> 作成日: 2026-11-25

## 用語

[README の用語](./README.md#用語)と [apache22-origin.md の用語](./apache22-origin.md#用語)に加えて、次の名前で書き分ける。

| 用語 | 指すもの |
|---|---|
| 関数 | このステップで作る CloudFront Functions の関数。名前は `<prefix>-viewer-ip-headers` を例にする |
| 関数のスタック | 関数を作る CloudFormation のスタック `<prefix>-step2-5-viewer-ip-function`（`cloudformation/step2-5-viewer-ip-function.yml`） |
| ステップ 2 のスタック | ディストリビューションのスタック `<prefix>-step2-cloudfront`。関数を付けるのは、このスタックの更新 |
| 利用者の要求の段階 | CloudFront が利用者から要求を受けた直後（`viewer-request`）。関数はここで動く |
| ログ用のヘッダー | 関数が付ける `X-Viewer-IP`。利用者の IP だけが入る |

## このステップの結果

| 項目 | 前 | 後 |
|---|---|---|
| 導入先の稼働サーバーに届く `X-Forwarded-For` | 利用者が付けた値の末尾に、CloudFront が利用者の IP を足したもの（前の値は偽れる） | 利用者の IP だけ（CloudFront がさらに末尾へ足すと「IP, IP」。どちらでも末尾は利用者の IP） |
| `Client-IP`・`True-Client-IP`・`X-Cluster-Client-IP`・`Forwarded` | 利用者が付けたまま届く | 消える |
| `X-Viewer-IP` | ない（利用者が付ければ、その値が届く） | 利用者の IP だけ |
| httpd のアクセスログ | 送り元は CloudFront の IP | `LogFormat` に `%{X-Viewer-IP}i` を足すと、利用者の IP が出る（[httpd の設定](#25-3-httpd-のアクセスログに出す)） |
| アプリの `request.remote_ip`（Rails 4.2） | 偽の `X-Forwarded-For`・`Client-IP` の影響を受ける | 利用者の IP になる見込み（試していない） |
| アプリの `request.ip` と `REMOTE_ADDR` | CloudFront の IP | 変わらない見込み（Rack は先に `REMOTE_ADDR` を見るため。試していない） |
| 利用者 | — | 影響しない（ヘッダーを整えるだけ） |

## 行うこと

| 番号 | すること | 道具 |
|---|---|---|
| 2.5-1 | 関数を作る | CloudFormation（`step2-5-viewer-ip-function.yml`、関数のスタック） |
| 2.5-2 | ステップ 2 のディストリビューションに関数を付ける | ステップ 2 のスタックの更新（パラメータ `ViewerRequestFunctionArn`） |
| 2.5-3 | httpd のアクセスログに利用者の IP を出す | 導入先の稼働サーバーの httpd の設定（Apache 2.2） |
| 確認 2.5 | CloudFront を通して、届くヘッダーとログを確かめる | `curl`、httpd のアクセスログ |

ステップ 3（DNS の切り替え）の前に行うと、利用者の要求がまだ CloudFront を通らないので、影響なく確かめられる。切り替えの後に足すこともできる（本番の要求に効く）。

### なぜ別のスタックにするか

関数はディストリビューションとは別のリソースなので、関数だけを関数のスタックで作り、ディストリビューションには ARN を渡して付ける。関数の中身を、ディストリビューションと切り離して直せる。付ける部分はディストリビューションの設定なので、ステップ 2 のスタックの更新で行う（コンソールや CLI で直接付けると、スタックの定義と実物がずれる）。

## 2.5-1. 関数を作る

関数のスタックを作る。置くリージョンはステップ 2 と同じ（例 `ap-northeast-1`）。端末では変更セットを作るところまで行い、中身の確認と実行は AWS のコンソールで行う（[変更セットをコンソールで実行する](./definitions.md#変更セットをコンソールで実行する)）。

```bash
aws cloudformation deploy --region ap-northeast-1 --no-execute-changeset \
  --template-file cloudformation/step2-5-viewer-ip-function.yml \
  --stack-name <prefix>-step2-5-viewer-ip-function \
  --parameter-overrides FunctionName=<prefix>-viewer-ip-headers
```

実行した後、出力 `FunctionArn` を控える。

```bash
aws cloudformation describe-stacks --region ap-northeast-1 \
  --stack-name <prefix>-step2-5-viewer-ip-function \
  --query 'Stacks[0].Outputs[?OutputKey==`FunctionArn`].OutputValue' --output text
```

### 関数のコード

定義（`step2-5-viewer-ip-function.yml` の `FunctionCode`）に、そのまま書いている。実行の環境は `cloudfront-js-2.0`。

```javascript
function handler(event) {
  const request = event.request;
  const headers = request.headers;
  const viewerIp = event.viewer.ip;

  delete headers['client-ip'];
  delete headers['true-client-ip'];
  delete headers['x-cluster-client-ip'];
  delete headers['forwarded'];

  headers['x-forwarded-for'] = { value: viewerIp };
  headers['x-viewer-ip'] = { value: viewerIp };

  return request;
}
```

| 行 | 意味 |
|---|---|
| `event.viewer.ip` | CloudFront に接続してきた相手の IP。利用者が proxy を通していれば、その proxy の IP。ディストリビューションは IPv6 を無効にしているので、IPv4 |
| `delete headers[...]` | 利用者が自分で付けられる、IP を名乗るヘッダーを消す。`Client-IP` は Rails の `remote_ip` も読むので、偽の値が入らないようにする |
| `headers['x-forwarded-for'] = ...` | `X-Forwarded-For` を利用者の IP だけに作り直す。利用者が付けた前の値（偽れる）は消える |
| `headers['x-viewer-ip'] = ...` | ログ用のヘッダー。利用者が同じ名前で送ってきても上書きされる。CloudFront が `X-Forwarded-For` に足すかどうかに左右されず、1 つの値になる |
| `return request` | 書き換えた要求をそのまま先へ進める（応答は作らない） |

ヘッダーの名前は、関数の中では小文字で扱う（AWS のドキュメントの決まり）。`X-Real-IP` と `X-Forwarded-Proto` は関数で足せない（足すと 502）ので使っていない。

### 料金

月 200 万件までは無料で、それを超えると 100 万件ごとに $0.10（[apache22-origin.md のコストの試算](./apache22-origin.md#コストの試算)）。関数は、ディストリビューションへのすべての要求で動く。

## 2.5-2. ディストリビューションに関数を付ける

ステップ 2 のスタックを、パラメータ `ViewerRequestFunctionArn` に 2.5-1 の `FunctionArn` を渡して更新する。ほかのパラメータは、ステップ 2 で渡した値のまま。関数は既定の動作（すべてのパス）の、利用者の要求の段階に付く。

**手順のステップ 2 は CDK で作るが、CDK の定義にはこのパラメータをまだ入れていない**（2026-11-25 時点。YAML の `step2-cloudfront.yml` だけ）。CDK で作ったステップ 2 のスタックに付けるには、先に CDK の定義（`step2_cloudfront.py` と `common.py` の `define_distribution`）に同じものを足す必要がある。YAML で作ったスタックなら、次で変更セットを作れる。

```bash
aws cloudformation deploy --region ap-northeast-1 --no-execute-changeset \
  --template-file cloudformation/step2-cloudfront.yml \
  --stack-name <prefix>-step2-cloudfront \
  --parameter-overrides ViewerRequestFunctionArn=<2.5-1 の FunctionArn> \
  [ステップ 2 で渡したほかのパラメータ]
```

変更セットで、ディストリビューションが置き換え（Replacement）ではなく変更になることを確かめてから、コンソールで実行する。反映（ディストリビューションの状態が `Deployed` に戻る）まで数分かかる。

## 2.5-3. httpd のアクセスログに出す

導入先の稼働サーバー（Apache 2.2）の `LogFormat` に、ログ用のヘッダーを足す。確認 2.5 の間は、`X-Forwarded-For` も並べて出す。末尾の `%h` は、接続してきた相手（CloudFront の IP）として残す。

```apache
# 利用者の IP（X-Viewer-IP）を先頭に置く。末尾の %h は接続してきた相手（CloudFront）
LogFormat "%{X-Viewer-IP}i %l %u %t \"%r\" %>s %b \"%{Referer}i\" \"%{User-Agent}i\" xff=\"%{X-Forwarded-For}i\" from=%h" cloudfront_combined
CustomLog logs/access_log cloudfront_combined
```

- `LogFormat` と `%{...}i` は Apache 2.2 でも同じ書き方（`mod_log_config`）
- 設定を変えた後は `apachectl configtest` で確かめてから `apachectl graceful` で読み直す
- ステップ 4 で直接の接続を止めるまでは、稼働サーバーへ直接来た人が `X-Viewer-IP` を偽って付けられる（関数を通らないため）。そのため、ステップ 4 の前は、ログの `X-Viewer-IP` は `from=` が CloudFront の IP の行だけを信用する
- ログを読み込んでいる仕組み（集計、監視）があるなら、項目の並びが変わることを伝える。並びを変えたくなければ、`%{X-Viewer-IP}i` を末尾に足すだけにする

## 確認 2.5（ステップ 3 へ進む条件）

DNS を変える前に、ステップ 2 の確認 2 と同じく `--connect-to` で CloudFront を通して送る。偽のヘッダーを付けて送り、導入先に届いた値を httpd のアクセスログで見る。

```bash
curl -sS -o /dev/null -w '%{http_code}\n' \
  --connect-to app.example.com:443:dxxxx.cloudfront.net:443 https://app.example.com/ \
  -H 'X-Forwarded-For: 192.0.2.1' -H 'Client-IP: 192.0.2.2' -H 'X-Viewer-IP: 192.0.2.3'
```

導入先の稼働サーバーで:

```bash
tail -n 5 /var/log/httpd/access_log
```

| 確かめること | 期待 |
|---|---|
| 応答の状態 | ステップ 2 の確認 2 と同じ（関数で 502 などにならない） |
| 行の先頭（`X-Viewer-IP`） | 自分の端末のグローバル IP。`192.0.2.3` ではない |
| `xff=` | 自分の端末の IP だけ、または「IP, IP」。`192.0.2.1` が入っていない |
| `Client-IP` が消えたか | アプリのログか、IP を返す確認用の画面で `request.remote_ip` を見て、`192.0.2.2` でなく自分の IP になっている（確かめる手段があるときだけ） |
| `from=` | CloudFront の IP |

`xff=` が「IP, IP」になっていたら、CloudFront が関数の後に末尾へ足している。末尾は同じ利用者の IP なので、Rails の `remote_ip` には影響しない見込み。気になるなら、関数で `X-Forwarded-For` を作り直す代わりに消す形も試せる（消した後に CloudFront が足すなら「IP」だけになる。足さなければ `X-Forwarded-For` がなくなり、`remote_ip` が CloudFront の IP に戻るので、そのときは今の形に戻す）。

## 元に戻す

1. ステップ 2 のスタックを、`ViewerRequestFunctionArn` を空にして更新する（関数が外れる）
2. 反映を待ってから、関数のスタック `<prefix>-step2-5-viewer-ip-function` をコンソールで消す（付いている間は消せない）
3. httpd の `LogFormat` を元に戻すかは任意（`X-Viewer-IP` がなければ `-` が出るだけ）

## 確かめていないこと

| 項目 | 確かめ方 |
|---|---|
| 関数でヘッダーを消せるか（`delete headers[...]`）。AWS のドキュメントは、消せないヘッダー（Host など）を挙げるが、消す書き方の例はない | 確認 2.5（`Client-IP` が消えていること） |
| 関数で書き換えた `X-Forwarded-For` の後に、CloudFront が末尾に利用者の IP を足すか | 確認 2.5（`xff=` の値） |
| Rails 4.2 の `request.remote_ip` が利用者の IP になり、`request.ip` は CloudFront の IP のままか | ステージングで、アプリのログか、IP を返す確認用の画面で見る |
| 関数のスタックを置くリージョン（ステップ 2 と同じ `ap-northeast-1` で作れるか） | 2.5-1 の変更セットの作成と実行 |
| 関数のコードを変えたときに、`AutoPublish` で LIVE に出し直されるか（ドキュメントは「作ったとき」とだけ書く） | コードを変える前に確かめる。出ないなら、コンソールで公開する |

## 参考

AWS のドキュメントと照らし合わせた（2026-11-25）。

- [CloudFront Functions event structure（`event.viewer.ip`、ヘッダーは小文字、`request` を返す）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/functions-event-structure.html)
- [JavaScript runtime 2.0 features（`const`・`let` が使える）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/functions-javascript-runtime-20.html)
- [Restrictions on all edge functions（足せないヘッダー: `X-Forwarded-Proto`・`X-Real-IP`、読み取りだけのヘッダー: Host など）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/edge-function-restrictions-all.html)
- [Request and response behavior for custom origins（`X-Forwarded-For` に利用者の IP を足す・付ける）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/RequestAndResponseBehaviorCustomOrigin.html)
- [AWS::CloudFront::Function（`Name` は 1〜64 文字、`AutoPublish`、`FunctionMetadata.FunctionARN`）](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-cloudfront-function.html)
- [FunctionConfig（`Runtime` は `cloudfront-js-1.0` か `cloudfront-js-2.0`）](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-properties-cloudfront-function-functionconfig.html)
- [FunctionAssociation（CloudFront Functions は `viewer-request` か `viewer-response`）](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-properties-cloudfront-distribution-functionassociation.html)
