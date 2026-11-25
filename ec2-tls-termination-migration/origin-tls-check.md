# 導入先の稼働サーバーの TLS の確認結果

> 位置付け: 記録。[apache22-origin.md の進め方の 1](./apache22-origin.md#進め方の提案)（TLS 1.2 で応答できるかを確かめる）の結果と、その読み方をまとめる。
>
> 確かめた範囲: 導入先の稼働サーバーの上のコマンドと、手元からの `openssl s_client` の結果を読んだもの。**CloudFront を通した接続は、まだ確かめていない**（ステップ 2 の確認 2 で確かめる）。CloudFront の暗号の一覧、OS の保守の終わりの日付は、AWS・Red Hat の資料と照らし合わせていない。
>
> 作成日: 2026-11-25

## 用語

[apache22-origin.md の用語](./apache22-origin.md#用語)と同じ。加えて、次の名前で書き分ける。

| 用語 | 指すもの |
|---|---|
| 手元からの確認 | 作業者の端末から、導入先の稼働サーバーの 443 番へ `openssl s_client` で接続して見ること。CloudFront は通らない |
| CloudFront からの接続 | CloudFront がオリジンとして導入先の稼働サーバーへ接続すること。定義は TLS 1.2 だけを使う（`step2-cloudfront.yml` の `OriginSSLProtocols`） |

## 結論

**TLS 1.2 でつながる**。CloudFront からの接続も TLS 1.2 で通る見込みで、TLS の面では [案 1](./apache22-origin.md#提案-廃止までのつなぎとして2-つの案から選ぶ) もとれる。ただし、つながることと安全であることは別で、OS と OpenSSL は保守が終わっている見込み（[気を付けること](#気を付けること)）。

## 確かめたこと

導入先の稼働サーバーの上で:

| コマンド | 結果 |
|---|---|
| `openssl version` | `OpenSSL 1.0.1e-fips 11 Feb 2013` |
| `httpd -V` | `Apache/2.2.15 (Unix)`、`Server built: Jun 19 2018`、MPM は prefork、APR 1.3.9 |

手元からの確認（`openssl s_client -connect <Elastic IP>:443 -servername app.example.com -tls1_2`）:

| 項目 | 結果 | 意味 |
|---|---|---|
| つながった版 | `Protocol: TLSv1.2` | 定義の `OriginSSLProtocols`（TLS 1.2 だけ）と合う |
| 暗号 | `ECDHE-RSA-AES256-GCM-SHA384` | 今でも標準的な強い組み合わせ。CloudFront がオリジンとの間で使える暗号に含まれる見込み（一覧は確かめていない） |
| 鍵の交換 | ECDH、`prime256v1` | 一般的な楕円曲線で、問題ない |
| 証明書 | RSA 2048 ビット、Let's Encrypt（YR2）、期限は 2026-12-29 | CloudFront が求める、信頼できる認証局の証明書 |
| 証明書の連なり | YR2 → Root YR → ISRG Root X1 | ISRG Root X1 は広く信頼されているルートなので、CloudFront でも検証が通る見込み |
| 検証 | `Verification: OK` | 名前・期限・連なりとも正常 |
| SNI | `-servername` を付けて、正しい証明書が返った | Apache 2.2.15 でも SNI が効いている。CloudFront も SNI を付けて接続する |
| 再ネゴシエーション | `Secure Renegotiation IS supported` | 古い危ない方式ではない |
| Extended master secret | `no`（OpenSSL 1.0.1 にない機能） | CloudFront がこれを必須にしているという記述は知らない。つながらない理由にはならない見込み |

## なぜ古いのに通るのか

- OpenSSL 1.0.1 は、TLS 1.2 に初めて対応した系統。1.0.1e でも TLS 1.2 と GCM の暗号を使える
- `sh-4.1`、`1.0.1e-fips`、`Apache/2.2.15`、`Server built: Jun 19 2018` の組み合わせから、OS は CentOS 6 か RHEL 6 と見られる（推定）。Red Hat は版の番号を上げずに修正だけを取り込むので、`1.0.1e` の表示がそのまま 2013 年当時の中身とは限らない

## 気を付けること

| 点 | 内容 |
|---|---|
| CloudFront からの接続ではない | 今回は手元からの確認。本当の確認は、ステップ 2 の確認 2 で、CloudFront を通して 502 にならないことを見る |
| つながることと、安全であることは別 | CentOS 6 は 2020-11 に保守を終え、RHEL 6 の延長サポートも 2024-06 までと記憶している（**確かめていない**）。その後に見つかった OpenSSL・Apache の弱さには、修正が出ていない見込み。[提案](./apache22-origin.md#提案-廃止までのつなぎとして2-つの案から選ぶ)の「案 2 は OS と Apache の古さによる差し迫った危険を避ける案」に当たる話で、TLS 1.2 が通っても変わらない |
| ほかの版を受け付けているか | TLS 1.0・1.1、SSLv3 を受けているかは、今回の結果からは分からない。CloudFront からの接続には関係しないが、ステップ 4 で直接の接続を止めるまでは、外から古い版でつながれる余地になる。確かめるなら `-tls1`、`-tls1_1` で同じコマンドを試す（手元の OpenSSL が古い版を無効にしていると、結果が出ないことがある） |

## 確かめていないこと

| 項目 | 確かめ方 |
|---|---|
| CloudFront を通して TLS 1.2 でつながるか | ステップ 2 の確認 2（502 にならないこと） |
| CloudFront がオリジンとの間で使う暗号の一覧に、`ECDHE-RSA-AES256-GCM-SHA384` が入っているか | AWS のドキュメント（CloudFront とオリジンの間の、使える暗号の一覧） |
| OS の版と保守の終わり | 導入先の稼働サーバーで `cat /etc/redhat-release`。保守の終わりは Red Hat・CentOS の告知で確かめる |
| TLS 1.0・1.1、SSLv3 を受け付けているか | 上の「ほかの版を受け付けているか」 |
