# 稼働サーバーが Apache 2.2 のときの対応

> 位置付け: 参考（検討中）。B. CloudFront → EC2 への移行で、導入先の稼働サーバーの Apache が **2.2 で、`mod_remoteip` がない**と分かった（2026-11-24 に確定）。今の httpd の資料（[cloudfront-to-ec2-httpd.md](./cloudfront-to-ec2-httpd.md)）と [client-ip-restoration.md](./client-ip-restoration.md) は Apache 2.4 を前提に書いているので、2.2 で変わる点、進め方、利用者の IP の復元の選択肢をここにまとめる。手順の全体は [README](./README.md#ステップの流れ)。
>
> 確かめた範囲: Apache 2.2 と 2.4 の書き方の違いは Apache の仕様に基づく。**Apache 2.2 のコンテナでも、導入先の稼働サーバーでも試していない**。httpd の資料の設定は Apache 2.4.56 のコンテナで確かめたもの（2026-11-10）。
>
> 作成日: 2026-11-24（前に中継のソフトを置く場合と、その置き場所の比べ方、CloudFront Functions と NLB・Global Accelerator の選択肢、コストの試算を足した: 2026-11-24。B の名前と証明書（C3・C4・C5）を足した: 2026-11-25。冒頭の提案を足した: 2026-11-25。導入先のシステムが廃止予定であることを前提に、提案を直した: 2026-11-25）

## 提案: 廃止までのつなぎとして、2 つの案から選ぶ

導入先の稼働サーバーは Apache 2.2 で、Apache 2.2 は 2017 年に保守を終えている（最後の版は 2.2.34）。この移行で CloudFront と WAF を前に置いても、Apache 2.2 そのものの古さは直らない。**導入先のシステムは廃止する予定で、時期は決まっていない**（2026-11-25 時点）。そのため、OS と Apache の更新という根本の対応はとらず、廃止までの間、利用者の IP の復元と、導入先をどこまで守るかを合わせて、次の 2 つの案から選ぶことを提案する。

案 1 は、**コストを最小にする案**。今の計画のまま CloudFront から導入先へ直接送り、CloudFront Functions で利用者の IP をヘッダーに整えて渡す。料金はほぼかからず、導入先の変更も設定の数行で済む。ただし、CloudFront からの TLS は古い Apache 2.2 と OpenSSL が直接受け（TLS 1.2 でつながることは確かめた）、届いた要求もそのまま Apache 2.2 が処理する。案 2 は、**OS と Apache の古さによる差し迫った危険を避ける案**。新しい OS の中継用のインスタンスを前に置き、TLS の受け口、利用者の IP の復元、要求の絞り込みをそこで行う。導入先は中継用のインスタンスからしか受けないので外から直接さらされず、導入先の設定も変えずに済む。代わりにサーバーが 1 台増え、月 $12 前後の料金と運用の手間がかかる。どちらも廃止までのつなぎで、廃止のときに片付ける。

| | **案 1: CloudFront Functions でヘッダーを整える** | **案 2: 前に中継用のインスタンスを置く（C3 ＋ A1、または C4）** |
|---|---|---|
| 構成 | 今の計画（ステップ 1〜4）のまま、CloudFront から導入先の稼働サーバーへ直接送る。CloudFront Functions で `X-Forwarded-For` を利用者の IP だけに作り直し、偽のヘッダーを消す（[詳しく](#cloudfront-functions-でヘッダーを整える)） | CloudFront と導入先の間に、新しい OS の中継用のインスタンスを置く。中継用のインスタンスが TLS を受け、利用者の IP の復元と秘密のヘッダーの照合を行い、導入先へ渡す（[詳しく](#b-の名前と証明書c3c4c5)、[図](./dedicated-relay-patterns.svg)） |
| 導入先の稼働サーバーへの変更 | `LogFormat` に 1 項目、秘密のヘッダーの照合を 2.2 の書き方で足す | 変えない（Apache 2.2、証明書、HTTP-01 での更新とも今のまま） |
| 利用者の IP | httpd のアクセスログは直る。アプリの `remote_ip` は、アプリを変えずに直る見込み。httpd の判定は WAF のルールに移す | 中継用のインスタンスのログと判定で直る。アプリの `remote_ip` も直る見込み |
| CloudFront からの TLS | **導入先の Apache 2.2 と古い OpenSSL が受ける**。TLS 1.2 でつながることは手元から確かめた（[進め方の 1](#進め方の提案)、2026-11-25） | 中継用のインスタンス（新しい OpenSSL）が受ける。導入先の TLS の古さは、VPC の中の区間だけに閉じる |
| 導入先がさらされる範囲 | CloudFront を通った要求は、そのまま Apache 2.2 に届く。WAF の国での絞り込みとステップ 4 の制限で、届く相手は減る | 導入先の 443 番は中継用のインスタンスからだけ受ける。中継用のインスタンスで、要求の大きさ・メソッド・ヘッダーを絞ってから渡せる |
| 残る弱み | Apache 2.2 の弱さ（構文の解釈、モジュールの不具合）は、WAF で防げる分を除いて残る | 中継用のインスタンスが渡した要求は、Apache 2.2 とアプリが処理するので、その弱さは残る（減るのは、さらされる範囲と、TLS の区間） |
| 増える運用 | 関数 1 つとその定義 | **サーバーが 1 台増える**（OS の更新、監視、バックアップ）。C3 ＋ A1 は ACM の証明書を取り出して置き直す仕組み、C4 は certbot と 80 番の公開 |
| 料金の目安 | ほぼ $0（CloudFront Functions は月 200 万件まで無料） | 月 $12 前後 ＋ EBS（t4g.micro と パブリック IPv4）。C3 ＋ A1 は年 $14 前後を加える（[コストの試算](#コストの試算)） |
| 廃止のときの片付け | 関数とその定義を消す（CloudFront ごと消すなら、それに含まれる） | 中継用のインスタンス、そのセキュリティグループ、証明書（C3 ＋ A1 は ACM の証明書と取り出しの仕組み、C4 は `relay.example.com` のレコード）を消す。廃止までの期間が短いほど、作る手間が割に合わない |
| 向いているとき | 廃止が近い、または廃止の時期が決まるまでの対応を軽く済ませたい | 廃止の時期が見えないまま、Apache 2.2 を外から直接届く所に置き続けることを、安全の面で受け入れられない |

どちらの案も、CloudFront と WAF を使い続ける。どちらも、Apache 2.2 の保守切れそのものは直さない。導入先のシステムは廃止する予定なので、OS と Apache の更新はしない前提で、2 つの案は廃止までの間をどこまで守るかの違い。

### 選び方

| 条件 | 選ぶ案 |
|---|---|
| TLS 1.2 の確認（進め方の 1）が通らない | **案 2**（案 1 は、導入先に手を入れない限りとれない）。手元からの確認は通った（2026-11-25）ので、今は当たらない |
| 廃止の時期が近い（決まった）。利用者の IP はログとアプリで足りる | **案 1** |
| 安全の要求（監査、取引先の基準など）で、保守の切れたソフトを外から直接届く所に置けない | **案 2**（廃止の時期にかかわらず） |
| **廃止の時期が決まっていない（今）** | **案 1 で始め、見直す時期を決めておく**。次のどれかが起きたら案 2 を足す: 見直す時期を過ぎても廃止の時期が決まらない、安全の要求が出た、Apache 2.2・OpenSSL 1.0.1・OS に外から突ける重大な弱さが公表された。案 2 を足しても CloudFront Functions はそのまま使え、変わるのは CloudFront のオリジンと、ステップ 4 の制限の対象 |

案 2 の中では、C3 ＋ A1 と C4 を次の点で選ぶ（[比べ方](#c3--a1-と-c4-の比べ方)）。

- C3 ＋ A1: 新しい名前と中継用のインスタンスの 80 番の公開を避けたいとき。ACM の料金（年 $14 前後）と、証明書を取り出して置き直す仕組みを受け入れる
- C4: 料金をかけず、証明書を中継用のインスタンスの中で完結させたいとき。`relay.example.com` の追加と、80 番の公開を受け入れる

### 決めるために要ること

| 項目 | 誰が・どう |
|---|---|
| 導入先が TLS 1.2 で応答できるか | **済み**。手元から TLS 1.2 でつながった（2026-11-25、[記録](./origin-tls-check.md)） |
| 利用者の IP の使い道（ログだけか、アプリの判定か、httpd の判定か） | アプリのコードと httpd の設定を探す（[進め方の 2](#進め方の提案)） |
| 廃止の時期（今は決まっていない）。決まらない場合に、案 1 のままでよいかを見直す時期 | サービスの持ち主に確かめる |
| 求める安全の水準（保守の切れたソフトを外から届く所に置いてよいか） | サービスの持ち主と、安全の担当に確かめる |
| サーバーを 1 台増やす運用と料金を受け入れられるか | 運用の担当に確かめる |

## 用語

[README の用語](./README.md#用語)と [design-decisions.md の用語](./design-decisions.md#用語)に加えて、次の名前で書き分ける。

| 用語 | 指すもの |
|---|---|
| 導入先の稼働サーバー | この移行を行う稼働サーバー。Apache 2.2 で、`mod_remoteip` がない |
| 利用者の IP | 利用者の端末（またはその手前の proxy）が CloudFront に接続したときの送り元の IP |
| httpd のアクセスログ | 稼働サーバーの httpd の `access.log` |
| httpd の判定 | httpd の設定で、IP を使って許可・拒否すること（2.2 では `Allow from`・`Deny from`、`RewriteCond %{REMOTE_ADDR}` など） |
| アプリの判定 | アプリが利用者の IP を使って許可・制限・記録すること（Rails の `request.remote_ip`、`request.ip`） |
| 他者のモジュール | Apache の本体に含まれず、別に入手してビルドするモジュール（`mod_rpaf` など） |
| 中継のソフト | 導入先の稼働サーバーの上で Apache 2.2 の前に置き、CloudFront からの HTTPS を受けて、Apache へ HTTP で渡すソフト（nginx、Caddy、Apache 2.4、自前で作るもの） |

## 分かったことと、影響

- 導入先の稼働サーバーは Apache 2.2 で、`mod_remoteip` はない（`mod_remoteip` は Apache 2.4 から本体に含まれるモジュール）
- 今の httpd の資料の設定のうち、2.4 の書き方のものは 2.2 ではそのまま動かない（下の「2.2 ではそのまま動かない設定」）
- 古い Apache 2.2 が古い OpenSSL と組み合わさっていると、CloudFront からの TLS 1.2 の接続に応答できないおそれがあった（定義は CloudFront から稼働サーバーへの接続を TLS 1.2 だけにしている。`step2-cloudfront.yml` の `OriginSSLProtocols`）。手元から確かめ、**TLS 1.2 でつながる**ことが分かった（2026-11-25、[記録](./origin-tls-check.md)）

## 進め方の提案

| 順番 | すること | 内容 | 状態 |
|---|---|---|---|
| 1 | **TLS 1.2 で応答できるかを確かめる** | 導入先の稼働サーバーで `openssl version` と `httpd -V`。手元から `openssl s_client -connect <Elastic IP>:443 -servername app.example.com -tls1_2` が通るか。通らなければ、CloudFront からの接続が 502 になる。**ほかのすべてより先に確かめる** | **済み**（2026-11-25。TLS 1.2 でつながる。[記録](./origin-tls-check.md)） |
| 2 | **利用者の IP の使い道を確かめる** | アプリのコードの `remote_ip`・`request.ip`・`REMOTE_ADDR`、httpd の設定の `Allow from`・`Deny from`・`%{REMOTE_ADDR}` を探し、ログだけか、アプリの判定か、httpd の判定かを分ける | 未 |
| 3 | **利用者の IP の復元の方法を決める** | 2 の結果で、下の「選択肢」から選ぶ | 未 |
| 4 | **httpd の資料と手順書を 2.2 の書き方に直す** | httpd の資料、準備の 3、ステップ 4 の設定例を、2.2 の書き方にする。[client-ip-restoration.md](./client-ip-restoration.md) にも 2.2 の前提を足す | 未 |
| 5 | **2.2 の設定を試す** | Apache 2.2 のコンテナで確かめる（2.2 のイメージの取得が要るので、量を確かめてから行う）。あるいはステージングの稼働サーバーで確かめる | 未 |

## 2.2 ではそのまま動かない設定

今の httpd の資料の設定（2.4）と、2.2 での書き方。2.2 の書き方は試していない。

| 設定 | 今の資料（2.4） | 2.2 では |
|---|---|---|
| 秘密のヘッダーの照合（ステップ 4） | `Require expr` でヘッダーの値を照合する | `Require` がない。`SetEnvIf X-Origin-Verify "^<値>$" from_cloudfront` と、`Order deny,allow`・`Deny from all`・`Allow from env=from_cloudfront` で書き直す（値の中の正規表現の記号はエスケープする） |
| HTTP-01 の検証のパス（443 番） | `Require all granted` | `Order allow,deny` と `Allow from all` に書き直す |
| 利用者の IP の復元 | `mod_remoteip` | 使えない（下の「選択肢」） |
| 偽の `X-Forwarded-For` を消す（`RequestHeader unset`） | `mod_headers` | 2.2 にもあるので、同じ書き方で使える見込み |
| `KeepAliveTimeout` | 同じ | 同じ |
| SSL/TLS の設定 | 今のまま | 今のまま。TLS 1.2 でつながることは確かめた（進め方の 1） |

## 利用者の IP の復元の選択肢（Apache 2.2・`mod_remoteip` なし）

### 届け方は 2 つしかない

利用者の IP を Apache まで届ける方法は、大きく 2 つしかない。

| 届け方 | 仕組み | 当てはまるもの |
|---|---|---|
| ヘッダーで渡す | 途中の中継が接続をいったん受け、利用者の IP をヘッダーに書いて渡す。Apache から見た接続の相手（`REMOTE_ADDR`）は中継の IP になる | CloudFront、CloudFront Functions、Lambda@Edge、ALB、前に置く中継のソフト |
| 送り元の IP をそのまま保つ | 途中で接続を受けずに通す。Apache から見た接続の相手が利用者の IP になる | NLB（送り元の IP を保つ設定）、Global Accelerator（同じ） |

CloudFront を通すと CloudFront が接続を受けるので、その後ろの NLB や Global Accelerator が保てるのは CloudFront の IP になる。そのため、**CloudFront と WAF を使う限り、届け方は「ヘッダーで渡す」だけ**で、選択肢の違いは、そのヘッダーを誰が作り・誰が読むか（Apache のモジュール、中継のソフト、アプリ、ログ）になる。CloudFront Functions・Lambda@Edge・ALB は、ヘッダーの作り方を変えられるだけで、Apache の `REMOTE_ADDR` は変えられない。

ALB の上に処理を組み込むこともできない。ALB は `X-Forwarded-For` の扱い（足す・そのまま・消す）を選べるだけで、要求を書き換える処理を挟めない（転送先に Lambda を置く機能は、Lambda が応答を返す形で、中継ではない）。ALB に WAF を付けて IP での判定を移すことはできるが、CloudFront に付けた WAF で判定するのと同じ働き。

### 選択肢の一覧

利用者の IP を戻す場所（層）ごとに並べる。○ は直る、△ は一部だけ、× は直らない。

| 層 | 方法 | httpd のアクセスログ | httpd の判定 | アプリ（`REMOTE_ADDR`・`remote_ip`） | 重さ |
|---|---|---|---|---|---|
| Apache のモジュール | 他者のモジュールをビルドして入れる（`mod_rpaf`、2.2 向けに移植された `mod_remoteip` など） | ○ | ○ | ○ | 1 ファイル前後のビルド（`apxs` と開発用のヘッダーが要る）。Apache の更新よりは軽い |
| Apache の設定（モジュールなし） | `LogFormat` にヘッダー（`%{CloudFront-Viewer-Address}i` か `%{X-Forwarded-For}i`）を足す | ○ | × | × | 設定 1 行 |
| | `mod_setenvif` か `mod_rewrite` でヘッダーの値を見て、`Allow from env=...` などで許可する | — | △（ヘッダーで判定する。直接の接続を止めるまでは偽れる） | × | 設定だけ |
| アプリ（Rack・Rails） | 小さな Rack ミドルウェアで、`REMOTE_ADDR` を `CloudFront-Viewer-Address` の IP に書き換える | × | × | ○（`request.ip`・`remote_ip`・それを使う gem もまとめて直る） | 数行のコード |
| | Rails の `trusted_proxies` に CloudFront の範囲を書く | × | × | △（`remote_ip` だけ。`request.ip` と `REMOTE_ADDR` は CloudFront の IP のまま） | 設定 1 か所と、範囲の更新 |
| CloudFront | オリジンリクエストポリシーを `AllViewerAndCloudFrontHeaders-2022-06`（ID `33f36d7e-f396-46d9-90e0-52428a34d9dc`）に替え、`CloudFront-Viewer-Address` を付けさせる（ログ・アプリの方法の材料になる） | — | — | — | 定義の ID 1 つ |
| | **CloudFront Functions（か Lambda@Edge）で、ヘッダーを信用できる形に整える**。`X-Forwarded-For` を利用者の IP だけに作り直し、利用者が偽って付けたヘッダー（`Client-IP` など）を消す（[下の節](#cloudfront-functions-でヘッダーを整える)） | ○（`LogFormat` に `%{X-Forwarded-For}i`） | × | △（`remote_ip`・`request.ip` は、アプリを変えずに利用者の IP になる見込み。`REMOTE_ADDR` は CloudFront の IP のまま） | 関数を 1 つ足す（定義も）。要求ごとに料金 |
| AWS の側で判定する | IP での許可・拒否を、httpd ではなく WAF のルールに移す（WAF は本当の利用者の IP を見る） | — | ○（判定ごと WAF へ移す） | — | WAF のルールを足す（ステップ 1.5 の定義） |
| AWS の側でログを残す | CloudFront のアクセスログか、WAF のログを有効にする | ○（httpd のアクセスログの代わり） | — | — | 設定と料金 |
| 前に中継のソフトを置く | 導入先の稼働サーバーの上で、中継のソフトを Apache 2.2 の前に置く（[下の節](#前に中継のソフトを置く場合)） | ○（中継のソフトのログ。Apache のログも `%{X-Forwarded-For}i` で信用できる値になる） | ○（中継のソフトで判定） | △（`remote_ip`・`request.ip` は利用者の IP になる見込み。`REMOTE_ADDR` は `127.0.0.1`） | 構成が変わる。Apache 2.2 の TLS 1.2 の心配も消える |
| CloudFront と WAF をやめる | **NLB か Global Accelerator で、送り元の IP を保ったまま稼働サーバーへ渡す**（[下の節](#nlbglobal-accelerator-で送り元の-ip-を保つwaf-をやめる場合)） | ○（そのまま） | ○（そのまま） | ○（`REMOTE_ADDR` が利用者の IP） | 構成が変わる。**WAF を付けられない**ので、この移行の目的（WAF による防御）を捨てることになる |
| 何もしない | httpd のアクセスログとアプリの送り元は CloudFront の IP のまま | × | × | × | なし |

CloudFront と WAF を使ったまま、Apache 2.2 の `REMOTE_ADDR` まで直せるのは、他者のモジュールか、前に中継のソフトを置く方法だけ（中継のソフトの場合は、中継のソフトの側で直る）。アプリの層（Rack ミドルウェア）は、アプリから見た `REMOTE_ADDR` だけを直す。

### CloudFront Functions でヘッダーを整える

設定の例と CloudFormation の定義は [ステップ 2.5](./step2-5-viewer-ip-function.md)（オプション）にまとめた。

AWS のドキュメントで確かめたこと（2026-11-24）:

- CloudFront Functions は、利用者の要求の段階（viewer request）で動き、利用者の IP を `event.viewer.ip` として受け取れる。ヘッダーを足したり書き換えたりできる
- Lambda@Edge は、オリジンへの要求の段階（origin request）でも動き、利用者の IP を `clientIp` として受け取れる。ヘッダーを足せる
- `X-Forwarded-For` は、関数で書き換えられない・足せないヘッダーの一覧に入っていない（`X-Real-IP`・`X-Forwarded-Proto` は足せない側に入っている）

できそうなこと:

- 関数で `X-Forwarded-For` を利用者の IP だけに作り直し、`Client-IP` などの利用者が付けたヘッダーを消す
- Apache 2.2 のログは、`LogFormat` に `%{X-Forwarded-For}i` を足せば信用できる値になる
- Rails の `request.remote_ip` は、信頼しない IP の中で `X-Forwarded-For` の末尾を選ぶので、偽の値が消えれば、アプリを変えずに利用者の IP になる見込み

`CloudFront-Viewer-Address`（オリジンリクエストポリシーを替える案）との違いは、利用者が付けた偽のヘッダーを消せることと、アプリを変えずに済む見込みがあること。CloudFront Functions の方が Lambda@Edge より軽く、料金も安い（[コストの試算](#コストの試算)）。

確かめていないこと（使うなら、先に AWS のドキュメントとステージングで確かめる）:

| 項目 | 確かめ方 |
|---|---|
| 関数で書き換えた `X-Forwarded-For` の後に、CloudFront がさらに末尾へ利用者の IP を足すか | ステージングで、稼働サーバーに届く `X-Forwarded-For` を httpd のアクセスログに出して見る |
| `Client-IP` を関数で消せるか | AWS のドキュメントの、関数で扱えないヘッダーの一覧と、ステージングでの確認 |
| Rails 4.2 の `request.remote_ip` が、整えたヘッダーで利用者の IP になるか | ステージングで、アプリのログか、IP を返す確認用の画面で見る |

### NLB・Global Accelerator で送り元の IP を保つ（WAF をやめる場合）

AWS のドキュメントで確かめたこと（2026-11-24）:

- NLB は、インスタンスを転送先にすると、既定で利用者の IP を送り元のまま渡す（送り元の IP を保つ設定）。TCP と TLS の転送先で使える。NLB と転送先は同じ VPC（か、つないだ VPC）にある必要がある
- Global Accelerator も、ALB・EC2 のインスタンス・セキュリティグループ付きの NLB へ、利用者の IP を保って渡せる

できること: Apache 2.2 の `REMOTE_ADDR` がそのまま利用者の IP になり、モジュールも設定も要らない。NLB で TLS を受ければ（ACM の証明書）、Apache 2.2 の TLS 1.2 の心配も消える見込み。

欠点:

- **WAF を付けられない**（NLB にも Global Accelerator にも付かない）。この移行の目的（[design-decisions.md の構成](./design-decisions.md#構成)）を捨てることになる。国での絞り込みもできなくなる（NLB のセキュリティグループでは国を指定できない）
- Global Accelerator の後ろに ALB と WAF を置くと、ALB が接続を受けるので、EC2 から見た送り元は再び ALB の IP になる
- NLB（か Global Accelerator）の料金がかかる

向いているとき: WAF をやめ、IP での制限をセキュリティグループで済ませる、と方針を変えるときだけ。今は当たらない。

### 使い道ごとの組み合わせ（モジュールを入れない場合）

| 直したいもの | 組み合わせ |
|---|---|
| httpd のアクセスログ | CloudFront Functions でヘッダーを整える ＋ `LogFormat` に `%{X-Forwarded-For}i`。または、CloudFront に `CloudFront-Viewer-Address` を付けさせる ＋ `LogFormat` に 1 項目 |
| アプリの判定 | CloudFront Functions でヘッダーを整える（アプリを変えずに済む見込み）。または、`CloudFront-Viewer-Address` ＋ Rack ミドルウェアで `REMOTE_ADDR` を書き換える |
| httpd の判定 | 判定を WAF のルールに移す |

3 つを合わせれば、Apache に手を入れずに全部をまかなえる。どれか 1 つだけなら、その行だけでよい。httpd の判定まで Apache の中で直したいなら、他者のモジュールのビルドになる。

### 注意

| 点 | 内容 |
|---|---|
| ヘッダーが偽られる | ステップ 4 で直接の接続を止めるまでは、稼働サーバーへ直接来た人が `CloudFront-Viewer-Address` や `X-Forwarded-For` を偽って付けられる。Rack ミドルウェアや `mod_setenvif` の判定は、秘密のヘッダーが合う要求にだけ効かせるか、ステップ 4 の後に有効にする |
| `X-Forwarded-For` で信用できる値 | CloudFront は末尾に利用者の IP を足す。それより前の値は利用者が付けたもので、偽れる |
| オリジンリクエストポリシーを替えるとき | `AllViewerAndCloudFrontHeaders-2022-06` は `AllViewer` の中身（Host ヘッダー、Cookie、クエリ文字列のすべて）に CloudFront のヘッダーを足したもの。定義の変更は、YAML の `step2-cloudfront.yml` と CDK の `common.py` の `define_distribution` の両方 |

## 前に中継のソフトを置く場合

導入先の稼働サーバーの上で、中継のソフトが 443 番（と 80 番）を受け、Apache 2.2 は `127.0.0.1:8080` などで HTTP だけを受ける形にする。CloudFront から見たオリジンは、同じ稼働サーバーの 443 番のままで、ステップ 1〜4 の順番と定義（CloudFormation・CDK）は変わらない。

```
利用者 → CloudFront →（HTTPS）→ 中継のソフト :443 →（HTTP、同じサーバーの中）→ Apache 2.2 :8080 → Passenger・Rails
```

### どの中継のソフトでも共通して変わること

| | 内容 |
|---|---|
| **利用者の IP の復元** | 中継のソフトが、CloudFront の範囲から来た要求の `X-Forwarded-For` から利用者の IP を取り出し、ログと判定に使う。Apache へは `X-Forwarded-For` を「利用者の IP だけ」に作り直して渡す |
| **アプリにも効く** | Rails は `127.0.0.1` を信頼する中継として扱うので、`request.remote_ip` と `request.ip` は `X-Forwarded-For` の利用者の IP になる見込み（試していない）。`REMOTE_ADDR` そのものは `127.0.0.1` のまま |
| **TLS 1.2 の心配が消える** | CloudFront からの TLS を中継のソフト（新しい OpenSSL）が受けるので、Apache 2.2 と古い OpenSSL の TLS 1.2 の問題（[進め方の 1](#進め方の提案)）を避けられる |
| **秘密のヘッダーの照合・IP での判定** | 中継のソフトで行う。Apache 2.2 の書き方（[2.2 ではそのまま動かない設定](#22-ではそのまま動かない設定)）に直さなくてよい |
| **httpd のアクセスログ** | 中継のソフトのログに利用者の IP が出る。Apache のログも、`LogFormat` に `%{X-Forwarded-For}i` を足せば信用できる値になる（中継のソフトが作り直した値なので） |
| 増える作業: Apache の設定 | 443 番と証明書の設定を外し、`127.0.0.1:8080` で HTTP だけを受ける形にする。稼働中のサーバーの受け口を入れ替えるので、切り替えのための時間帯が要る |
| 増える作業: HTTPS の認識 | Apache が HTTP で受けるので、Rails が HTTPS の要求だと分かるように、中継のソフトから `X-Forwarded-Proto: https` を渡す。渡さないと、リダイレクト先や Cookie の `secure` が崩れる |
| 増える作業: 証明書 | オリジンの証明書（Let's Encrypt）とオリジンの証明書の更新は、中継のソフトの側に移る |
| 増える作業: 運用 | 動かすもの・更新するもの・監視するものが 1 つ増える |

### 4 つのパターンの比べ方

各ソフトの細かい仕様は、それぞれの公式のドキュメントでまだ確かめていない（一般的な機能の比較）。

| パターン | 利点 | 欠点 | 採用する条件 |
|---|---|---|---|
| **nginx** | 中継のソフトとしていちばん標準的で、資料と事例が多い。利用者の IP の復元は `realip` モジュールの設定（`set_real_ip_from` に CloudFront の範囲、`real_ip_header X-Forwarded-For`）で素直に書ける。今の certbot の運用（webroot）をそのまま移せる | 導入先の OS が古いと、パッケージがないか、パッケージの版が古い。CloudFront の範囲の一覧の更新は自分で仕組みを作る。証明書の取得・更新は certbot に任せる（nginx 自身はしない） | **基本の案**。導入先の OS に、安全の更新が続いている nginx のパッケージを入れられるとき |
| **Caddy** | 1 つの実行ファイルで入れやすい。証明書の取得・更新を自分で行う（certbot が要らない）。設定が短い。`trusted_proxies` と `client_ip_headers` の設定で利用者の IP を取り出せる | Go で作られているので、古いカーネルでは新しい版が動かないことがある。nginx より事例が少ない。CloudFront の後ろでの証明書の取得の経路（HTTP-01 が CloudFront を通る）を確かめる必要がある。範囲の一覧の更新は自分で仕組みを作るか、他者のプラグインを使う | 証明書の管理まで任せたいとき。OS が古くて nginx のパッケージが入らないが、カーネルは Caddy の動作の条件を満たすとき |
| **Apache 2.4** | 今の httpd の資料（2.4 の書き方。`mod_remoteip`・`Require expr`）が、そのまま使える。Apache の書き方を学び直さなくてよい。certbot の運用もそのまま | 古い OS では 2.4 のパッケージがないことが多い。自分でビルドすると、更新も自分で追うことになる。2.2 と 2.4 が同じサーバーに並び、どちらの設定かを取り違えやすい | 導入先の OS に、安全の更新が続いている Apache 2.4 のパッケージを入れられるとき。あるいは、将来 Apache 2.2 を 2.4 に置き換える前提で、先に前へ置いておきたいとき |
| **Go で自前で作る** | 標準のライブラリ（`net/http/httputil` の `ReverseProxy`）で、数十〜百数十行で書ける。1 つの実行ファイルで入れやすい。設定では書けない独自の振り分けを入れられる | 外から直接受けるサーバーを自分で保守する。タイムアウトや大きさの上限など安全のための設定、大きなアップロードや WebSocket などの細かい振る舞い、証明書の入れ替え、範囲の一覧の更新、安全の更新を、すべて自分で作り・追う。作った人がいなくなった後の保守が難しい。古いカーネルでは新しい Go が動かないことがある（Caddy と同じ条件） | **設定では書けない独自の振り分けが要るとき**か、**他者のソフトを入れられない決まりがあるとき**だけ。今の目的（利用者の IP の復元、秘密のヘッダーの照合、TLS を受けること）は、どれも nginx・Caddy の設定で書けるので、今は当たらない |

ほかに、Traefik・Envoy（1 台の前に置くだけなら設定と運用が重い）、Varnish（自分では HTTPS を受けられない）、HAProxy（中継に徹するならよいが、証明書は certbot と組み合わせる）もある。別の EC2 や ALB を前に置く形は、料金がかかり、Apache から見た送り元がそのサーバーの IP になるだけなので、同じ稼働サーバーの上に置く方が軽い。

### 置き場所: 同じサーバーか、専用のインスタンスか

専用の EC2 インスタンスを用意できるかどうかで、置き方が 2 つに分かれる。

```
A. 同じサーバーに置く（専用のインスタンスを用意できない）
利用者 → CloudFront →（HTTPS）→ 導入先の稼働サーバー [中継のソフト :443 → Apache 2.2 :8080]

B. 専用のインスタンスに置く（用意できる）
利用者 → CloudFront →（HTTPS）→ 中継用のインスタンス [中継のソフト] →（VPC の中）→ 導入先の稼働サーバー [Apache 2.2]
```

| | A. 同じサーバーに置く | B. 専用のインスタンスに置く |
|---|---|---|
| 中継のソフトを入れる OS | 導入先の稼働サーバーの古い OS。パッケージがない、古い、カーネルが古くて Go で作られたもの（Caddy・自前）が動かない、ということが起きうる | **新しい OS（例 Amazon Linux 2023）を選べる**。安全の更新が続く版を入れられる |
| 導入先の稼働サーバーへの変更 | Apache を 443 番から外し、`127.0.0.1:8080` で受ける形に入れ替える。稼働中の受け口を変えるので、切り替えのための時間帯が要る | **少なくできる**。中継のソフトから今の Apache の 443 番へそのまま渡せば、Apache の設定を変えずに済む見込み（中継のソフトの側で、古い TLS の版や暗号の相手も受け入れるように設定する。VPC の中の通信なので許容しやすい）。試していない |
| TLS 1.2 の心配（Apache 2.2 と古い OpenSSL） | 中継のソフトが CloudFront からの TLS を受けるので消える | 同じく消える |
| 利用者の IP の復元 | 中継のソフトで行う。Rails は `127.0.0.1` を信頼する中継として扱うので、`remote_ip` は利用者の IP になる見込み | 中継のソフトで行う。Rails は中継用のインスタンスのプライベート IP（`10.0.0.0/8` など）を信頼する中継として扱うので、同じく利用者の IP になる見込み（試していない）。Apache 2.2 のログは `%{X-Forwarded-For}i` で |
| オリジンの証明書 | 中継のソフトに移す（Let's Encrypt と、オリジンの証明書の更新） | 導入先の稼働サーバーの証明書（`app.example.com`）と更新は今のまま。中継用のインスタンスの証明書は、ACM の証明書（C3 ＋ A1）か、別の名前 `relay.example.com` の証明書（C4）を持たせる案で検討中（[B の名前と証明書](#b-の名前と証明書c3c4c5)） |
| 稼働サーバーへの直接の接続を止める | ステップ 4 のまま（CloudFront のプレフィックスリストと秘密のヘッダーの照合） | **導入先の稼働サーバーは、中継用のインスタンスのセキュリティグループからだけ受ければよい**。インターネットからの 80・443 番を閉じられ、将来はプライベートサブネットへ移すこともできる。秘密のヘッダーの照合は中継用のインスタンスで行う |
| 料金 | 増えない | インスタンスと EBS の料金が増える（数字は確かめていない） |
| 運用 | 動かすものが 1 つ増える（同じサーバーの中） | **サーバーが 1 台増える**。OS の更新、監視、バックアップ、SSM で入れる状態にすることが要る |
| 性能・資源 | 同じサーバーの CPU・メモリを分け合う | 別のサーバーなので、互いに影響しない。経路が 1 つ増えるが、VPC の中なので遅れは小さい見込み |
| 止まったとき | 中継のソフトが止まると、サイトが止まる（今の Apache 1 つと同じ） | 中継用のインスタンスが止まると、サイトが止まる。2 台にして振り分けるなら、ALB（オプションの C）に近い形になる |
| 定義（CloudFormation・CDK） | 変わらない（オリジンは同じサーバー） | 中継用のインスタンスとそのセキュリティグループの定義が要る。CloudFront のオリジンの名前が、中継用のインスタンスの名前（C4 なら `relay.example.com`）に替わる |
| ほかのサーバーとの共用 | できない | 将来、ほかの古いサーバーの前にも同じインスタンスを置ける |

| 置き場所 | 採用する条件 |
|---|---|
| **A. 同じサーバーに置く** | 導入先の古い OS に、安全の更新が続いている中継のソフトを入れられる。CPU とメモリに余裕がある。料金とサーバーの台数を増やしたくない |
| **B. 専用のインスタンスに置く** | 導入先の OS が古く、中継のソフトをまともに入れられない。導入先の稼働サーバー（Apache 2.2）の設定をできるだけ変えたくない。インスタンスの料金と、サーバーが 1 台増える運用を受け入れられる。将来、導入先の稼働サーバーをインターネットから切り離したい、またはほかの古いサーバーの前にも置きたい |

B を選ぶときは、次も考え直す。

- **ALB（オプションの C）との比べ方**: B は「自分で運用する ALB」に近い。ALB なら OS の更新がなく、証明書に ACM を使える（ALB の料金はかかる）。中継のソフトで独自の振り分けや細かい設定をしたいなら B、運用を減らしたいなら ALB
- **今の手順との関係**: ステップ 2 のオリジンの名前が中継用のインスタンスに替わり、ステップ 4 の制限の対象も、導入先の稼働サーバーと中継用のインスタンスの 2 つに分かれる。中継用のインスタンスを作るステップも 1 つ増える

### 4 つのパターンを置き場所ごとに見る

各ソフトの細かい仕様（パッケージの有無、設定の名前）は確かめていない。

| パターン | A. 同じサーバーに置く | B. 専用のインスタンスに置く | まとめ |
|---|---|---|---|
| **nginx** | 導入先の古い OS に、安全の更新が続いている nginx のパッケージがあるかしだい。あれば、`realip` と今の certbot の運用でいちばん素直に組める。なければ、自分でビルドすることになり、更新も自分で追う | 新しい OS のパッケージで入れられる見込み。導入先の Apache の 443 番へは、中継の側で古い TLS も受け入れるよう設定して渡す。certbot は中継用のインスタンスで動かす | **A・B のどちらでも基本の案**。A ではパッケージの有無が分かれ目 |
| **Caddy** | 1 つの実行ファイルで入れやすいが、導入先のカーネルが古いと新しい版が動かない。動けば、証明書の取得・更新まで任せられる | カーネルの心配がない。証明書の取得・更新を任せられ、設定が短い。導入先の Apache の 443 番への中継で、古い TLS の相手を受け入れる設定ができるかは確かめる | **B なら有力**（証明書の管理を任せたいとき）。A はカーネルの版しだい |
| **Apache 2.4** | 古い OS では 2.4 のパッケージがないことが多い。入れられても、2.2 と 2.4 が同じサーバーに並び、どちらの設定かを取り違えやすい | 新しい OS のパッケージで入れられる見込み。今の httpd の資料（`mod_remoteip`・`Require expr`）がそのまま使える。`mod_proxy` で導入先の Apache の 443 番へ中継する | **B なら、Apache の書き方に慣れた運用を続けたいときの案**。A は勧めない |
| **Go で自前で作る** | カーネルが古いと、新しい Go で作ったものは動かない。古い Go で作ると、その Go 自体の安全の更新が止まっている。保守もすべて自前 | カーネルの心配はないが、外から直接受けるサーバーの保守（安全のための設定、細かい振る舞い、証明書の入れ替え、安全の更新）はすべて自前のまま | **A・B のどちらでも、独自の振り分けが要るか、他者のソフトを入れられない決まりがあるときだけ**。今は当たらない |

置き場所と組み合わせたお勧めは、次のとおり。

| 状況 | お勧め |
|---|---|
| 導入先の OS に、安全の更新が続く nginx のパッケージがある | A. 同じサーバーに nginx |
| 導入先の OS が古く、まともに入れられない。専用のインスタンスを用意できる | B. 専用のインスタンスに nginx（証明書の管理を任せたいなら Caddy、Apache の書き方を続けたいなら Apache 2.4） |
| 導入先の OS が古く、専用のインスタンスも用意できない | 中継のソフトはあきらめ、[利用者の IP の復元の選択肢](#利用者の-ip-の復元の選択肢apache-22mod_remoteip-なし)の「使い道ごとの組み合わせ」で済ませる。TLS 1.2 の確認（[進め方の 1](#進め方の提案)）が通ることが前提 |

### B の名前と証明書（C3・C4・C5）

B を選んだときに、導入先の稼働サーバーの構成を変えずに、名前と証明書をどう持つかを比べた。変えない構成は、Apache 2.2、`app.example.com` の Let's Encrypt の証明書、HTTPS で受けること、HTTP-01 での更新の 4 つ。中継用のインスタンスの証明書に、Let's Encrypt の DNS-01（TXT レコードを更新のたびに書き換える）は使わない（決めたこと: 2026-11-25）。ACM の DNS 検証（検証用の CNAME を一度置けば済む。ステップ 1 で使っている）は、これとは別に扱う。中継用のインスタンスの運用に、AWS のマネージドの仕組み（ACM、EventBridge、SSM）を使ってよい前提とする。

![専用の中継用のインスタンスを置く 3 つのパターン](./dedicated-relay-patterns.svg)

| パターン | CloudFront から中継用のインスタンスへ | 中継用のインスタンスの証明書 | 状態 |
|---|---|---|---|
| **C3 ＋ A1 同じ名前の証明書を ACM で持つ** | HTTPS。証明書が Host（`app.example.com`）に合う | ACM のエクスポートできる証明書 `app.example.com`（導入先とは別の 1 枚） | **検討中**（下に詳しく）。Let's Encrypt の HTTP-01 で取る形は、2 台の検証の要求がぶつかるので採らない |
| **C4 別の名前を付ける** | HTTPS。証明書がオリジンの名前（`relay.example.com`）に合う | `relay.example.com` | **検討中**（下に詳しく） |
| C5 VPC オリジンで HTTP | HTTP（VPC の中） | 要らない | 検討していない。プライベートサブネットと、外への通信の経路（NAT ゲートウェイなど）が要る（[options/vpc-origin.md](./options/vpc-origin.md)） |

#### C3 で HTTP-01 を使わない理由

中継用のインスタンスも `app.example.com` を Let's Encrypt の HTTP-01 で取ると、導入先の稼働サーバーの検証の要求と、同じパス `/.well-known/acme-challenge/<トークン>` で CloudFront に来る。トークンは毎回違うので、CloudFront のビヘイビア（パスのパターン）ではどちら宛てかを見分けられない。443 番を使う TLS-ALPN-01 は、CloudFront が TLS を終端するので使えない。振り分ける手立ては 3 つあるが、どれも複雑なので採らない。

| 手立て | 仕組み | 採らない理由 |
|---|---|---|
| H1 オリジングループで 404 なら次へ | acme のビヘイビアの送り先をオリジングループ（1 番目: 導入先、2 番目: 中継用のインスタンス）にし、導入先が 404 を返したら中継用のインスタンスに問い合わせ直す。CloudFront は 404 での切り替えを選べ、GET は切り替えの対象（AWS のドキュメント、2026-11-25） | CloudFront の定義が増える。導入先が知らないトークンに 404 を返すこと、404 をキャッシュしない設定が要る |
| H2 中継用のインスタンスが受け、無ければ導入先へ | acme のビヘイビアを中継用のインスタンスへ送り、自分のトークンでなければ導入先へ渡す | 中継用のインスタンスが止まると、導入先の更新も止まる |
| H3 トークンを導入先に置く | 中継用のインスタンスの certbot が、検証のファイルを SSH で導入先の置き場所（webroot）に書く | 導入先へ書き込む権限が要る。導入先が止まると、中継用のインスタンスの更新も止まる |

ACM の証明書は、HTTP の経路を使わずに DNS 検証で発行・更新されるので、この問題が起きない。

#### ACM の証明書を EC2 に置く 2 つの方法

| | **A1 ACM のエクスポートできる証明書（採用）** | A2 ACM for Nitro Enclaves |
|---|---|---|
| 仕組み | ACM で発行し、証明書・秘密鍵・中間証明書を取り出して、中継用のインスタンスに置く | 秘密鍵はインスタンスの中の分離された領域（エンクレーブ）にあり、外に出ない。ACM がそこへ証明書を届ける |
| 検証 | DNS 検証（ステップ 1 と同じ検証用の CNAME） | 同じ |
| 更新 | ACM が期限の 45 日前に自動で更新し、用意ができたら知らせる。**取り出して置き直すのは自分で行う** | ACM が更新し、エンクレーブ側が定期的に取りに行って nginx・Apache の設定を入れ替える |
| 有効期間 | 198 日 | 読んだページには書かれていない |
| 料金 | $7.00 / 名前（発行時と更新のたび）。年に 2 回ほど更新するので年 $14 前後 | 証明書もエンクレーブも追加の料金なし |
| インスタンス | どれでもよい（**t4g.micro で可**） | エンクレーブに対応した型だけ。T 系（micro を含む）は対応の一覧になく、多くの系統で `.medium`・`.large` も外されている。インスタンスの料金が大きく上がる |
| 中継のソフト | 制限なし（nginx・Caddy・Apache 2.4・Go） | nginx と Apache だけ。Linux（例は Amazon Linux）。RSA の証明書だけ |
| 東京リージョン | 使える | 使える（対応しないリージョンの一覧にない） |

A1 を採る。micro のままで料金が年 $14 前後に収まり、中継のソフトも選べる。A2 は、更新の手作業がなく秘密鍵も外に出ないが、インスタンスの型が大きくなり、中継のソフトも限られる。

ほかの ACM の検証の方法は外した。HTTP での検証は CloudFront に付ける証明書のためのもの。メールでの検証は、更新のたびにドメインの持ち主の操作が要り、2027 年中に新規・更新とも廃止される予定。

#### C3 ＋ A1 の名前と証明書

| 名前・証明書 | 内容 |
|---|---|
| `app.example.com` | CloudFront を指す（今の計画のまま）。新しい名前は足さない |
| CloudFront の証明書 | ACM、`us-east-1`（ステップ 1 のまま） |
| 中継用のインスタンスの証明書 | ACM のエクスポートできる証明書、`app.example.com`、東京リージョン。CloudFront の証明書とは別の 1 枚。申請のときに取り出しを許可する（`RequestCertificate` の `Export` を `ENABLED`）。**作った後で取り出しを許可には変えられない**ので、ステップ 1 の証明書は流用できない |
| 検証用の CNAME | ステップ 1 で置いたものがそのまま効く見込み。AWS のドキュメントは、CNAME は名前とアカウントごとに作られ、残っている間は同じ名前の証明書を検証し直さずに申請でき、どのリージョンでも効く、としている |
| 導入先の稼働サーバーの証明書 | Let's Encrypt の `app.example.com`、HTTP-01（今のまま） |
| CloudFront のオリジンの名前 | 中継用のインスタンスのパブリック DNS 名（2 つ目のオリジンは、検証の要求のための導入先のパブリック DNS 名） |

#### C3 ＋ A1 の経路

```
メイン:
利用者 →（HTTPS、app.example.com）→ CloudFront
  →（HTTPS、オリジンは中継用のインスタンスのパブリック DNS 名、Host は app.example.com を転送）→ 中継用のインスタンス
  →（HTTPS、宛先は導入先のプライベート IP、SNI と Host は app.example.com）→ 導入先の稼働サーバー（Apache 2.2）

導入先の稼働サーバーの証明書の更新（今の計画と同じ）:
Let's Encrypt →（http://app.example.com/.well-known/acme-challenge/…）→ CloudFront
  →（/.well-known/acme-challenge/* のビヘイビア、HTTP 80）→ 導入先の稼働サーバー

中継用のインスタンスの証明書の更新（HTTP の経路を使わない）:
ACM が DNS 検証で更新 → 知らせ（EventBridge）→ 取り出して中継用のインスタンスに置き、中継のソフトを読み直す
```

#### C3 ＋ A1 の設定の要点

| 区間・もの | 設定 |
|---|---|
| CloudFront の既定のビヘイビア（中継用のインスタンスへ） | オリジンは中継用のインスタンスのパブリック DNS 名、HTTPS（443）。Host を転送する（今の `AllViewer` のまま）。中継用のインスタンスの証明書（`app.example.com`）が Host に合う |
| CloudFront の acme のビヘイビア（導入先へ） | C4 と同じ（パスは `/.well-known/acme-challenge/*`、HTTP 80、キャッシュ無効） |
| 中継用のインスタンスから導入先へ | C4 と同じ（宛先はプライベート IP、SNI と Host は `app.example.com`） |
| 中継用のインスタンスの 443 番 | CloudFront のプレフィックスリストからだけ受ける。秘密のヘッダーの照合もここで行う |
| 中継用のインスタンスの 80 番 | **開けない**（証明書の更新に使わない） |
| 導入先の稼働サーバー | C4 と同じ（443 番は中継用のインスタンスから、80 番は CloudFront のプレフィックスリストから。Apache 2.2 は変えない） |

#### 取り出して置き直す仕組み

ACM は更新した証明書を自動では配らない（AWS のドキュメントは「取り出した証明書の配置は自分で管理する」「更新されたらすぐ使い始める」としている）。更新のたびに、次を行う仕組みを作る。

1. 取り出す: `aws acm export-certificate`（API は `ExportCertificate`）。パスフレーズ（4〜128 文字、`#`・`$`・`%` は使えない）が必須で、秘密鍵はそれで暗号化された PKCS #8 の PEM で返る。中間証明書は、取り出す証明書を含まない形で返る
2. 秘密鍵の暗号を解いて置く（例 `openssl rsa -in encrypted_key.pem -out decrypted_key.pem`）。中継のソフトが読める場所に、読める人を絞って置く
3. 中継のソフトを読み直す（nginx なら `nginx -s reload`）

きっかけは、次のどちらか。

| きっかけ | 仕組み | 利点 | 欠点 |
|---|---|---|---|
| **ACM のイベントを受ける** | EventBridge の「ACM Certificate Available」（発行・更新・取り込みのときに出る）を受けて、SSM の Run Command で中継用のインスタンスに 1〜3 を行わせる | 更新された直後に置き直せる | EventBridge のルールと Run Command の文書の定義が増える |
| 中継用のインスタンスで定期的に見る | cron などで ACM の証明書の有効期限を見て、変わっていたら 1〜3 を行う | 定義が少ない（インスタンスのロールとスクリプトだけ） | 置き直しが見る間隔の分だけ遅れる |

どちらでも、取り出しの権限をインスタンスのロールなどに付け、パスフレーズを Secrets Manager か SSM のパラメータストアに置く。置き直しに失敗したときに気付けるよう、「ACM Certificate Approaching Expiration」（公開の証明書は期限の 30 日前に出る）や、中継用のインスタンスが返す証明書の期限の監視も足す。

#### C3 ＋ A1 と C4 の比べ方

| | C3 ＋ A1 | C4 |
|---|---|---|
| 中継用のインスタンスの証明書 | ACM（`app.example.com`、取り出して置く） | Let's Encrypt（`relay.example.com`、HTTP-01） |
| 更新するもの | ACM。取り出して置き直す仕組みは自分で作る | 中継用のインスタンスの certbot（または Caddy） |
| 新しい名前 | 要らない | `relay.example.com` の A レコードを足す |
| 中継用のインスタンスの 80 番 | 開けない | インターネット全体に開ける |
| CloudFront のオリジンリクエストポリシー | 今の `AllViewer` のまま | `AllViewerExceptHostHeader` に替える |
| 秘密鍵 | ACM から取り出してディスクに置く | 中継用のインスタンスの中で作られ、外に出ない |
| 料金 | 年 $14 前後（$7.00 × 年 2 回ほど） | かからない |

#### C3 ＋ A1 で確かめたこと（2026-11-25）

- エクスポートできる証明書は、EC2 などどこにでも置け、DNS 検証で発行し、有効期間は 198 日、期限の 45 日前に ACM が更新して知らせる。配置は自分で管理する（[ACM exportable public certificates](https://docs.aws.amazon.com/acm/latest/userguide/acm-exportable-certificates.html)）
- 取り出しは `ExportCertificate`（`aws acm export-certificate`）。パスフレーズが必須で、秘密鍵は暗号化された PKCS #8 で返る。2025-06-17 より前に作った公開の証明書は取り出せない（[ExportCertificate](https://docs.aws.amazon.com/acm/latest/APIReference/API_ExportCertificate.html)、[Export an AWS Certificate Manager public certificate](https://docs.aws.amazon.com/acm/latest/userguide/export-public-certificate.html)）
- 取り出しを許可するかは申請のときに決め、後から変えられない（[CertificateOptions](https://docs.aws.amazon.com/acm/latest/APIReference/API_CertificateOptions.html)）
- 料金は $7.00 / 名前（ワイルドカードは $79.00）で、発行時と更新のときにかかる。取り出しの呼び出しは月 1 万回まで無料（[AWS Certificate Manager pricing](https://aws.amazon.com/certificate-manager/pricing/)）
- 検証用の CNAME は名前とアカウントごとで、残っている間は同じ名前の証明書を検証し直さずに申請でき、どのリージョンでも効く（[DNS validation](https://docs.aws.amazon.com/acm/latest/userguide/dns-validation.html)）
- ACM の検証は DNS・メール・HTTP。HTTP は CloudFront に付ける証明書のため。メールは 2027 年中に廃止の予定（[Validating domain ownership](https://docs.aws.amazon.com/acm/latest/userguide/domain-ownership-validation.html)）
- 「ACM Certificate Available」は発行・更新・取り込みのときに、「ACM Certificate Approaching Expiration」は公開の証明書で期限の 30 日前に出る（[Amazon EventBridge events](https://docs.aws.amazon.com/acm/latest/userguide/supported-events.html)）
- ACM for Nitro Enclaves は nginx と Apache だけ、Linux だけ、RSA だけ。公開の証明書とエンクレーブは追加の料金なし。T 系の型は対応の一覧にない（[ACM for Nitro Enclaves](https://docs.aws.amazon.com/enclaves/latest/user/nitro-enclave-refapp.html)、[Nitro Enclaves の要件](https://docs.aws.amazon.com/enclaves/latest/user/nitro-enclave.html)）

#### C4 の名前

| 名前 | 向き先 | 使うところ |
|---|---|---|
| `app.example.com` | CloudFront（今の計画のまま） | 利用者、導入先の稼働サーバーの証明書と HTTP-01 |
| `relay.example.com`（**新しく足す**。A レコード） | 中継用のインスタンスの Elastic IP | CloudFront のオリジンの名前、中継用のインスタンスの証明書と HTTP-01。**CloudFront には向けない**（オリジンの名前なので、向けるとループする） |
| 導入先の稼働サーバーのパブリック DNS 名 | 導入先の稼働サーバーの Elastic IP | CloudFront の 2 つ目のオリジン（検証の要求だけ） |
| 導入先の稼働サーバーのプライベート IP | — | 中継用のインスタンスから導入先への接続（DNS は引かない） |

#### C4 の経路

```
メイン:
利用者 →（HTTPS、app.example.com）→ CloudFront
  →（HTTPS、オリジン relay.example.com）→ 中継用のインスタンス
  →（HTTPS、宛先は導入先のプライベート IP、SNI と Host は app.example.com）→ 導入先の稼働サーバー（Apache 2.2）

導入先の稼働サーバーの証明書の更新（今の計画と同じ。CloudFront のビヘイビアで分ける）:
Let's Encrypt →（http://app.example.com/.well-known/acme-challenge/…）→ CloudFront
  →（/.well-known/acme-challenge/* のビヘイビア、HTTP 80）→ 導入先の稼働サーバー

中継用のインスタンスの証明書の更新（CloudFront を通らない）:
Let's Encrypt →（http://relay.example.com/.well-known/acme-challenge/…）→ 中継用のインスタンスの 80 番
```

2 つの更新は通る道が別（`app.example.com` は CloudFront、`relay.example.com` は中継用のインスタンスへ直接）なので、ぶつからない。

#### C4 の設定の要点

| 区間・もの | 設定 |
|---|---|
| CloudFront の既定のビヘイビア（中継用のインスタンスへ） | オリジンは `relay.example.com`、HTTPS（443）。**Host を転送しない**オリジンリクエストポリシーにする（マネージドの `AllViewerExceptHostHeader`、ID `b689b0a8-53d0-40ab-baf2-68738e2966ac`）。CloudFront は Host を `relay.example.com` にして送るので、名前と証明書がそろう。下の「Host を転送するかどうか」 |
| CloudFront の acme のビヘイビア（導入先へ） | パスは `/.well-known/acme-challenge/*`、オリジンは導入先の稼働サーバーのパブリック DNS 名、HTTP（80）、キャッシュ無効、Host は転送する（`AllViewer`） |
| 中継用のインスタンスから導入先へ | 宛先は導入先のプライベート IP。TLS の SNI と Host ヘッダーは `app.example.com` に**中継の側で決めて**入れる。導入先の証明書は `app.example.com` として検証できる |
| 中継用のインスタンスの 443 番 | CloudFront のプレフィックスリストからだけ受ける。秘密のヘッダーの照合もここで行う |
| 中継用のインスタンスの 80 番 | **インターネット全体に開ける**（Let's Encrypt は検証に使う IP を公開していない）。`/.well-known/acme-challenge/` にだけ応え、それ以外は 404 にするか接続を閉じる |
| 中継用のインスタンスの証明書 | `relay.example.com` を HTTP-01 で取る（certbot、Caddy なら自分で取る） |
| 導入先の稼働サーバーの 443 番 | 中継用のインスタンスのセキュリティグループからだけ受ける |
| 導入先の稼働サーバーの 80 番 | CloudFront のプレフィックスリストから（検証の要求だけが届く） |
| 導入先の稼働サーバー（Apache 2.2） | 変えない。知らないトークンに 404 を返すことだけ確かめる（https へリダイレクトすると、Let's Encrypt がリダイレクトに従ってまた CloudFront に来る） |

#### Host を転送するかどうか

| | Host を転送する（`AllViewer` など） | **Host を転送しない（`AllViewerExceptHostHeader`）** |
|---|---|---|
| 中継用のインスタンスに届く Host | `app.example.com` | `relay.example.com`（CloudFront が付け直す） |
| 証明書が合うか | 合う。AWS のドキュメントは、オリジンの証明書が「オリジンの名前」か「転送した Host」の**どちらか**に合えばよいとしている | 合う（オリジンの名前と Host が同じ） |
| CloudFront が送る SNI | ドキュメントに書かれていない。`app.example.com` になる見込み（502 の調べ方の記述からの推測）。中継用のインスタンスは、どの SNI にも `relay.example.com` の証明書を返す設定にしておく | `relay.example.com` になる見込み（明記はない） |
| 導入先へ渡す Host | 届いた値をそのまま渡せる | 中継の側で `app.example.com` に決めて渡す（SNI のために、どのみち決める） |
| 勧め | — | **こちら**。名前・証明書・SNI が `relay.example.com` でそろい、ドキュメントに書かれていない SNI の振る舞いに頼らない |

`AllViewerExceptHostHeader` は、利用者の位置のヘッダーも足して送る。`CloudFront-Viewer-Address` はその 1 つなので含まれる見込み（ポリシーの説明には名前が出ていない）。利用者の IP の復元に使うなら、確認 2 で届くことを確かめる。

#### C4 で増えるもの

- DNS の A レコード 1 つ（`relay.example.com`）
- 中継用のインスタンスの証明書と、その更新（HTTP-01、80 番の公開）
- CloudFront のオリジン 1 つと、ビヘイビアのオリジンリクエストポリシーの変更（今の定義は `AllViewer` を既定のビヘイビアに付けている）

#### C4 で確かめたこと（2026-11-25）

- CloudFront は、オリジンの証明書が「オリジンの名前」か「転送した Host」のどちらかに合えばよい。合わないと 502（[Using HTTPS with custom origins](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-https-cloudfront-to-custom-origin.html)、[HTTP 502 の SSL/TLS negotiation failure](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/http-502-bad-gateway.html)）
- `AllViewerExceptHostHeader` は Host 以外の利用者のヘッダー、すべての Cookie とクエリ文字列を送り、Host はオリジンの名前で付け直す（[Use managed origin request policies](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-managed-origin-request-policies.html)）。AWS の説明では API Gateway や Lambda の関数 URL のためのポリシーだが、ほかのオリジンで使えないとは書かれていない
- Let's Encrypt の HTTP-01 は 80 番だけ。リダイレクトには 10 回まで、80・443 番の http・https へだけ従い、https へのリダイレクトでも証明書は検証しない。検証に使う IP は公開していない（[Challenge Types](https://letsencrypt.org/docs/challenge-types/)、[FAQ](https://letsencrypt.org/docs/faq/)）

### 選ぶ前に確かめること

| 項目 | 確かめ方 | 決まること |
|---|---|---|
| OS の版とカーネルの版 | `cat /etc/system-release`（または `/etc/redhat-release`）、`uname -r` | nginx・Apache 2.4 のパッケージを入れられるか、Caddy・自前の Go が動くか |
| 空いているメモリ | `free -m` | 中継のソフトを 1 つ足す余裕があるか |
| アプリが HTTPS の判定を使っているか | アプリの `force_ssl`、`request.ssl?` などを探す | `X-Forwarded-Proto` の渡し方を確かめる必要の大きさ |
| 専用のインスタンスを用意できるか | インスタンスの料金と、サーバーが 1 台増える運用（OS の更新、監視、バックアップ）を受け入れられるか | 置き場所が A か B か |

## コストの試算

利用者の IP の復元の選択肢ごとに、**今の計画（CloudFront ＋ 既定の WAF）に足される月額**を概算する。試算は 2026-11-24。数字はすべて米ドル（USD）。

### 前提

| 項目 | 値 | 根拠 |
|---|---|---|
| 要求の数 | **月 100 万件**（基準。1 秒あたり平均 0.4 件ほど）、参考に月 500 万件 | 要求の多いサービスではない想定（2026-11-24 の指示）。実際の件数は確かめていない |
| 1 か月の時間 | 730 時間 | 時間単位の料金を月額にするときの慣例（365 日 × 24 時間 ÷ 12） |
| WAF のログ 1 件の大きさ | 1.5 KB | 仮定（要求の見出しを含むため、CloudFront のログより大きいと見た）。実際のログで確かめていない |
| CloudFront のアクセスログ 1 件の大きさ | 0.75 KB | 仮定。CloudFront の料金のページの「1 要求あたり 750 バイトのログの配信は追加の料金なし」を目安にした |
| 応答 1 件の大きさ | 50 KB | 仮定（Global Accelerator のデータ転送の割増の計算にだけ使う） |
| Lambda@Edge の 1 回 | メモリ 128 MB、10 ミリ秒 | 仮定 |
| NLB・ALB の使用量 | 1 LCU（NLB は 1 NLCU） | 仮定（少ない要求での上限の見込み） |
| 専用のインスタンス | t4g.micro か t3.micro、パブリック IPv4 アドレス 1 つ | micro で概算（2026-11-24 の指示） |

### 単価（どこから取ったか）

「料金の一覧」は、AWS が公開している料金の一覧のファイル（Price List。`https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<サービス>/current/<リージョン>/index.json`）を指す。括弧の中は、ファイルの公開日と、使った項目（`usagetype`）。

| 単価 | 値 | 出どころ |
|---|---|---|
| WAF の web ACL | $5.00 / 月 | 料金の一覧 `awswaf`・`us-east-1`（2026-11-23。`USE1-WebACLV2`） |
| WAF のルール | $1.00 / 月 | 同（`USE1-Rule`） |
| WAF の要求 | $0.60 / 100 万件 | 同（`USE1-RequestV2-Tier1`。1,500 WCU まで） |
| WAF のログ（CloudWatch Logs への取り込み） | $0.50 / GB（最初の 10 TB） | 料金の一覧 `AmazonCloudWatch`・`us-east-1`（2026-11-19。`USE1-VendedLog-Bytes-WAFLogs`）。WAF の web ACL は `us-east-1` にあるので、ログも `us-east-1` |
| CloudWatch Logs の保存 | $0.03 / GB・月 | 同（`USE1-TimedStorage-ByteHrs`） |
| CloudFront Functions | 月 200 万回まで $0、それを超えると $0.10 / 100 万回 | 料金の一覧 `AmazonCloudFront`（2026-10-19。`Executions-CloudFrontFunctions`）。料金のページ（`https://aws.amazon.com/cloudfront/pricing/pay-as-you-go/`）にも「$0.10 per 1 million invocations」 |
| Lambda@Edge の要求 | $0.60 / 100 万件 | 料金の一覧 `AmazonCloudFront`（2026-10-19。`APN1-Lambda-Edge-Request`） |
| Lambda@Edge の計算 | $0.00005001 / GB・秒 | 同（`Lambda-Edge-GB-Second`） |
| CloudFront のアクセスログ（S3 への配信） | 配信は $0。S3 の保存の料金だけ | 料金のページ `https://aws.amazon.com/cloudfront/pricing/pay-as-you-go/`（2026-11-24 に読んだ） |
| S3 の保存（東京） | $0.025 / GB・月（最初の 50 TB） | 料金の一覧 `AmazonS3`・`ap-northeast-1`（2026-11-21。`APN1-TimedStorage-ByteHrs`） |
| EC2 t4g.micro（東京、Linux、オンデマンド） | $0.0108 / 時間 | AWS の料金のページが読み込む単価のデータ（`https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/ec2/USD/current/ec2-ondemand-without-sec-sel/Asia Pacific (Tokyo)/Linux/index.json`、2026-11-23 公開） |
| EC2 t3.micro（同） | $0.0136 / 時間 | 同 |
| パブリック IPv4 アドレス（東京、使用中） | $0.005 / 時間 | 料金の一覧 `AmazonVPC`・`ap-northeast-1`（2026-11-23。`APN1-PublicIPv4:InUseAddress`） |
| EBS gp3（東京） | **確かめられなかった** | 料金のページの本文に東京の値がなく、料金の一覧は EC2 のファイル（約 445 MB）の中にあるため取っていない |
| NLB（東京） | $0.0243 / 時間、$0.006 / NLCU・時間 | 料金の一覧 `AWSELB`・`ap-northeast-1`（2026-11-19。`APN1-LoadBalancerUsage`・`APN1-LCUUsage`） |
| ALB（東京） | $0.0243 / 時間、$0.008 / LCU・時間 | 同 |
| Global Accelerator | $0.025 / 時間、データ転送の割増 $0.010 / GB（アジア太平洋の中） | 料金のページ `https://aws.amazon.com/global-accelerator/pricing/`（2026-11-24 に読んだ） |

### 計算

| 選択肢 | 計算式 | 月 100 万件 | 月 500 万件 |
|---|---|---|---|
| 他者のモジュール、`LogFormat` にヘッダー、`mod_setenvif`、Rack ミドルウェア、Rails の `trusted_proxies` | AWS の料金は増えない | $0 | $0 |
| オリジンリクエストポリシーを替えて `CloudFront-Viewer-Address` を付けさせる | 追加の料金はない見込み（料金の一覧に該当する項目が見当たらない。確かめきれていない） | $0 | $0 |
| CloudFront Functions でヘッダーを整える | (要求の数 − 200 万) ÷ 100 万 × $0.10（200 万以下は $0） | $0 | (500 万 − 200 万) ÷ 100 万 × $0.10 = **$0.30** |
| Lambda@Edge でヘッダーを整える（参考） | 要求の数 ÷ 100 万 × $0.60 ＋ 要求の数 × 0.125 GB × 0.010 秒 × $0.00005001 | $0.60 ＋ $0.06 = **$0.66** | $3.00 ＋ $0.31 = **$3.31** |
| IP での判定を WAF のルールに移す | ルール 1 つ × $1.00（要求の料金は今の計画に含まれる） | **$1.00** | **$1.00** |
| WAF のログを残す | 要求の数 × 1.5 KB × ($0.50 ＋ $0.03)（1 か月分を保存する見込み） | 1.5 GB × $0.53 = **$0.80** | 7.5 GB × $0.53 = **$3.98** |
| CloudFront のアクセスログを S3 に残す | 要求の数 × 0.75 KB × $0.025（ほかに S3 の書き込みの要求の料金が少し） | 0.75 GB × $0.025 = **$0.02** | 3.75 GB × $0.025 = **$0.09** |
| 前に中継のソフトを置く（A. 同じサーバー） | AWS の料金は増えない（稼働サーバーの CPU・メモリを使う） | $0 | $0 |
| 前に中継のソフトを置く（B. 専用のインスタンス、t4g.micro） | 730 時間 × ($0.0108 ＋ $0.005) ＋ EBS | $7.88 ＋ $3.65 = **$11.53 ＋ EBS** | 同じ |
| 同（t3.micro） | 730 時間 × ($0.0136 ＋ $0.005) ＋ EBS | $9.93 ＋ $3.65 = **$13.58 ＋ EBS** | 同じ |
| NLB で送り元の IP を保つ（WAF をやめる） | 730 時間 × ($0.0243 ＋ 1 NLCU × $0.006) | $17.74 ＋ $4.38 = **$22.12** | 同じ |
| Global Accelerator で送り元の IP を保つ（WAF をやめる） | 730 時間 × $0.025 ＋ 要求の数 × 50 KB × $0.010 | $18.25 ＋ $0.50 = **$18.75** | $18.25 ＋ $2.50 = **$20.75** |
| （参考）ALB を前に置く（オプションの C） | 730 時間 × ($0.0243 ＋ 1 LCU × $0.008) | $17.74 ＋ $5.84 = **$23.58** | 同じ |

比べるための目安として、今の計画の WAF（web ACL ＋ ルール 2 つ ＋ 要求）は、月 100 万件で $5 ＋ $2 ＋ $0.60 = **$7.60**、月 500 万件で **$10.00**。

### まとめ

| 月額（月 100 万件） | 選択肢 |
|---|---|
| **$0** | 他者のモジュール、`LogFormat` にヘッダー、`mod_setenvif`、Rack ミドルウェア、Rails の `trusted_proxies`、`CloudFront-Viewer-Address`、**CloudFront Functions（月 200 万件まで）**、中継のソフトを同じサーバーに置く |
| **$1 前後** | IP での判定を WAF のルールに移す（$1.00）、WAF のログ（$0.80）、Lambda@Edge（$0.66）、CloudFront のアクセスログ（$0.02） |
| **$12〜14 ＋ EBS** | 中継のソフトを専用のインスタンス（micro）に置く |
| **$19〜24** | NLB・Global Accelerator（WAF をやめる場合）、ALB を前に置く |

要求の少ないサービスでは、AWS の料金で選択肢の差はほとんど付かない。差が出るのは、専用のインスタンス・NLB・Global Accelerator・ALB のように**時間で課金されるもの**を足すときだけ。それ以外は、料金よりも作業の量と保守の手間で選んでよい。

### 含めていないもの

| 項目 | 理由 |
|---|---|
| EBS gp3 の料金（専用のインスタンス） | 東京の単価を確かめられなかった。小さいディスク（数 GB）なので、月数ドル以内の見込み（確かめていない） |
| データ転送の料金 | CloudFront から利用者への転送など、今の計画と共通のもの。WAF をやめる選択肢（NLB・Global Accelerator）では CloudFront がなくなり、EC2 からインターネットへの転送の料金に変わるが、試算していない |
| 専用のインスタンスと稼働サーバーの間の転送 | 同じ AZ に置けば料金がかからない見込み（確かめていない） |
| 作業と保守の手間 | 料金ではないので含めない（[4 つのパターンの比べ方](#4-つのパターンの比べ方)と[置き場所の比べ方](#置き場所-同じサーバーか専用のインスタンスか)を見る） |
| 為替 | 米ドルのまま |

## 確かめていないこと

| 項目 | 確かめ方 |
|---|---|
| CloudFront を通して、導入先の稼働サーバーへ TLS 1.2 でつながるか（手元からは確かめた） | ステップ 2 の確認 2（502 にならないこと） |
| Apache 2.2 の保守の終わり（2017 年、最後の版 2.2.34） | Apache の公式の告知で確かめる（記憶に基づく） |
| 2.2 の書き方の設定（秘密のヘッダーの照合、HTTP-01 の検証のパス） | Apache 2.2 のコンテナか、ステージングの稼働サーバー（進め方の 5） |
| 利用者が自分で `CloudFront-Viewer-Address` を付けて送ったときに、CloudFront が上書きするか | AWS のドキュメントでは確かめられなかった。ステップ 2 の確認 2 で、自分で同じ名前のヘッダーを付けて送り、稼働サーバーに届く値を見る |
| CloudFront Functions で利用者の IP をヘッダーに入れられるか | AWS のドキュメントで確かめる（使う場合だけ） |
| 他者のモジュールが導入先の稼働サーバーでビルドできるか | 使う場合だけ、`apxs` と開発用のヘッダーがあるかから確かめる |
| 中継のソフトを置いたときに、Rails の `request.remote_ip` が利用者の IP になるか | 中継のソフトを選んだら、ステージングで確かめる |
| 中継のソフトの候補ごとの細かい仕様（設定の名前、古い OS での動作の条件） | 候補を絞ったら、それぞれの公式のドキュメントで確かめる |
| B で、導入先の Apache の設定を変えずに中継できるか（中継のソフトから古い TLS の 443 番へ渡せるか） | B を選んだら、ステージングで確かめる |
| C4 で、CloudFront が中継用のインスタンスへ送る SNI | ドキュメントに書かれていない。Host を転送しない形なら頼らずに済む。ステージングで中継用のインスタンスのログで見る |
| C4 で、`AllViewerExceptHostHeader` で `CloudFront-Viewer-Address` が届くか | 確認 2 で、中継用のインスタンスに届くヘッダーを見る |
| C3 ＋ A1 で、ステップ 1 の検証用の CNAME で東京リージョンの証明書がすぐ発行されるか | 申請して、検証の状態がすぐ「発行済み」になるかを見る（ドキュメントの記述からは、そうなる見込み） |
| C3 ＋ A1 で、更新の後に取り出し直す必要があるか | ドキュメントに明記がない（取り出しが別の操作なので、要る見込み）。最初の更新の前に、ステージングで確かめる |
| C3 ＋ A1 の取り出しに要る IAM の権限の名前 | 読んだページに書かれていない。IAM のアクションの一覧で確かめる |
| C4・C3 ＋ A1 で、導入先の稼働サーバーが知らないトークンに 404 を返すか | `curl -i -H 'Host: app.example.com' http://<EIP>/.well-known/acme-challenge/test` |

## 参考

- [Apache Module mod_remoteip（Apache 2.4 の Base のモジュール）](https://httpd.apache.org/docs/2.4/mod/mod_remoteip.html)（2026-11-18）
- [Add CloudFront request headers（CloudFront-Viewer-Address）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/adding-cloudfront-headers.html)（2026-11-18）
- [Use managed origin request policies（AllViewerAndCloudFrontHeaders-2022-06）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-managed-origin-request-policies.html)（2026-11-18。AllViewerExceptHostHeader: 2026-11-25）
- [Using HTTPS with custom origins（オリジンの証明書の名前）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/using-https-cloudfront-to-custom-origin.html)（2026-11-25）
- [HTTP 502 status code（SSL/TLS negotiation failure）](https://docs.aws.amazon.com/AmazonCloudFront/latest/DeveloperGuide/http-502-bad-gateway.html)（2026-11-25）
- [Let's Encrypt: Challenge Types](https://letsencrypt.org/docs/challenge-types/)・[FAQ](https://letsencrypt.org/docs/faq/)（2026-11-25）
- 2.4 の前提での利用者の IP の復元は [client-ip-restoration.md](./client-ip-restoration.md)、httpd の設定は [cloudfront-to-ec2-httpd.md](./cloudfront-to-ec2-httpd.md)
