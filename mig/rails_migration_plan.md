# レガシー Rails アプリケーション段階的移行計画

## 1. 目的と基本方針

既存 Rails アプリケーションの外部仕様、実行時の振る舞い、画面構成を復元し、それらを基準に新アプリケーションを段階的に構築する。一括移植は行わず、初期段階では既存 Controller を業務処理エンジンとして再利用する。

- 既存 Controller 内の業務ロジック、Model、SQL、Callback、Transaction は原則変更しない。
- 新規 API の設計・実装を前提とせず、既存 HTTP リクエストを新アプリケーションから再現する。
- 特定のフラグまたは Rails 標準の format 指定により JSON を返す仕組みを追加する。変更はレスポンス処理に限定する。
- UI を先行移行し、業務ロジックとデータ所有権は後から機能単位で移行する。
- 仕様・テスト・観測証拠を実装から独立した資産として管理する。

採用する設計手法は Strangler Fig Pattern、Anti-Corruption Layer (ACL)、Request Emulation、Characterization Testing、Contract Testing、Differential Testing、Branch by Abstraction とする。

## 2. 全体アーキテクチャ

### 初期移行時

```mermaid
flowchart TD
    B[Browser] --> G[Gateway / URL Routing]
    G -->|未移行画面| L[Legacy Rails Controller]
    G -->|移行済み画面| U[New UI]
    U --> A[Application / UseCase / DTO]
    A --> P[Application Port]
    P --> H[Legacy HTTP Adapter]
    H -->|既存HTTPリクエスト + JSON指定| L
    L --> D[既存業務ロジック / Model / SQL]
    D --> DB[(Legacy DB)]
    D --> R[Response Format Switch]
    R --> HTML[既存HTML / Redirect]
    R --> JSON[移行用JSON]
    JSON -.-> H
```

Gateway は論理的な責務であり、初期段階から独立サービスにする必要はない。新 UI と Application 層を同一アプリケーションに配置してもよい。

### 業務ロジック移行時

```mermaid
flowchart TD
    U[New UI] --> A[UseCase / Port]
    A --> F[Feature Flag / DI]
    F --> L[Legacy Adapter]
    F --> N[Native Implementation]
    L --> R[Legacy Rails]
    R --> DB[(Legacy DB)]
    N --> S[Repository]
    S --> ND[(移行対象のデータストア)]
```

データストアの分離はデータ所有権の移管後に行う。同じデータに対して新旧が無秩序に書き込む構成は採用しない。

## 3. 移行フェーズ

| Phase | 作業 | 完了条件 |
|---|---|---|
| 0 | 環境固定・棚卸し | 再現可能なテスト環境、基準コミット、対象一覧を確立 |
| 1 | 仕様復元・カバレッジ計測 | Routes、HTTP 契約、画面一覧、遷移図、未観測箇所を記録 |
| 2 | JSON 互換出力・Adapter 構築 | HTML と JSON の業務結果の等価性、認証・認可を検証 |
| 3 | UI の段階的再構築 | 対象画面の受入テスト合格、旧画面への切戻し可能 |
| 4 | UI 移行完了 | 対象業務シナリオが新 UI で実行可能 |
| 5 | 業務ロジックの部分移植 | UseCase 単位で新旧比較テスト合格 |
| 6 | データ所有権の移管 | 整合性、書き込み責任、切替・復旧手順を検証 |
| 7 | 旧 Rails 廃止 | 利用者・バッチ・外部連携を含め依存が解消 |

Phase 1〜5 は全機能を一括処理する必要はなく、業務機能単位で反復する。初期リリースでは Phase 2〜3 を優先する。

## 4. 既存仕様の復元

### 4.1 静的解析

| 対象 | 抽出情報 |
|---|---|
| Rails Routes | HTTP Method、Path、Controller、Action |
| Controller / Filter | パラメータ、分岐、認証、認可、render、redirect |
| Model / Service / SQL | 業務ルール、Validation、Callback、検索・集計 |
| View / Helper / JavaScript | 表示条件、入力項目、操作、画面内ロジック |
| DB Schema | テーブル、制約、関連、Index |
| Job / Mailer / Batch | 非同期処理、通知、外部副作用 |
| Request Spec / System Test | 既知の期待動作、入力、操作シナリオ |

Rails のバージョンに応じて `rails routes` または `rake routes` を利用する。Ruby の AST 解析は Prism または Parser を候補とする。

### 4.2 動的解析

既存 Request Spec と System Test を実行し、HTTP リクエスト、レスポンス、実行された Action、SQL、Job 等を対応付ける。SimpleCov で行・分岐カバレッジを計測する（対応バージョンを確認）。別プロセスの Rails サーバーを利用する System Test ではサーバー側にも計測を設定し、結果を統合する。

既存 OpenAPI があれば再利用する。未定義の HTML 向け HTTP 操作は HAR、テスト、Routes を基に別途契約化する。観測された例だけから必須項目や全エラー条件を確定しない。

### 4.3 カバレッジ

| 指標 | 分母・計測方法 |
|---|---|
| Line / Branch | 対象コードの実行可能行・分岐 |
| Route | 移行対象として確定した Method + Route |
| Action | 対象 Controller Action |
| API Contract | 定義済み入力・正常系・異常系ケース |
| Screen | 棚卸し済み画面・状態 |
| Transition | 定義済み画面遷移 |
| Role | 対象操作と権限ロールの組合せ |
| UseCase / State | 確認済み業務シナリオ・状態遷移 |
| Side Effect | 確認済み DB 更新・通知・Job 等 |

未知の仕様は分母に含められないため、発見済み仕様に対するカバレッジと明記する。未観測・未検証・対象外を区別し、コードカバレッジだけで移行完了を判断しない。

Line / Branch カバレッジは「各行・各分岐が少なくとも 1 回実行された」ことしか示さない。**カバレッジ 100% でも値のパターンや境界は網羅されず、値の網羅には別の物差しが要る。** 例えば `between?(1, 99)` は値 2 と 0 だけで分岐 100% になり、境界 1・99・100 の扱いが変わっても検出できない。複合条件（`a && b`）の組合せも数えない。値の網羅は次の指標で別に管理する。

| 指標 | 分母・計測方法 |
|---|---|
| Boundary | コードの比較・Validation・DB 制約・定数から棚卸しした境界のうち、境界値（直前・ちょうど・直後）で検証済みのもの |
| Mutation | コードを機械的に変更（`<`→`<=`、定数の増減、条件の反転など）した変異のうち、テストが検出したもの（Ruby では mutant） |
| Decision / Combination | 複合条件・ロール×状態などの組合せのうち、検証済みのもの |

（試行元: simpleapp/cart。行・分岐 100% の状態で、公開鍵キャッシュの 1 分・1 時間の境界が未検証であることを確認した。）

## 5. ブラウザ探索と画面資産の生成

既存 Selenium / Capybara System Test は維持する。新規の探索・通信収集・画像生成には Playwright を第一候補とする。本番の業務実行には原則使用しない。

```mermaid
flowchart TD
    A[認証・テストデータ準備] --> B[画面アクセス]
    B --> C[DOM / ARIA / Screenshot / HAR 保存]
    C --> D[リンク・フォーム・操作要素抽出]
    D --> E{許可済み未探索操作あり?}
    E -->|Yes| F[操作・状態遷移記録]
    F --> B
    E -->|No| G[画面カタログ・遷移図生成]
```

探索は URL だけでなく、ロール、モーダル、タブ、入力エラー、空状態、ページネーション、業務状態を考慮する。状態の正規化、探索深度、操作許可リストを設定する。既存 System Test のシナリオを探索の起点にする。

削除、決済、通知などは隔離されたテスト環境で明示的に許可した場合のみ実行する。HAR、DOM、画像から Cookie、CSRF、認証情報、個人情報を除去し、実データの持ち出しを防ぐ。

| 成果物 | 形式 |
|---|---|
| 個別画面キャプチャ | PNG |
| 画面構成一覧（サムネイル付き） | SVG / HTML |
| 画面遷移図（操作・条件付き） | SVG（Graphviz / Mermaid） |
| UI コンポーネント一覧 | HTML / SVG |
| DOM / ARIA | HTML / YAML |
| 通信記録 | HAR / JSON |
| 新旧画面差分 | PNG / HTML |

画像は実際の旧画面キャプチャから生成する。画面・遷移の正本は YAML / JSON とし、SVG は派生成果物とする。

```yaml
id: SCR-ORDER-001
name: 注文一覧
path: /orders
role: operator
states: [default, empty, error]
components:
  - id: order_search
    type: search_form
  - id: order_table
    type: data_table
actions: [search, paginate, open_detail]
contracts: [LEGACY-ORDER-LIST]
artifacts:
  screenshot: screenshots/SCR-ORDER-001.png
  dom: dom/SCR-ORDER-001.html
  network: har/SCR-ORDER-001.har
```

```yaml
id: TRN-ORDER-001
from: SCR-ORDER-001
to: SCR-ORDER-002
action: click_order_row
condition: order_exists
role: operator
```

## 6. 既存 Controller の JSON 互換出力

### 6.1 実装方針

既存 URL、HTTP Method、パラメータ、認証・認可、業務ロジックを維持し、出力形式だけを追加する。REST API としての再設計は初期移行の対象外とする。

| 方式 | 適用条件 | 優先度 |
|---|---|---|
| JSON View の追加 | 暗黙的レンダリングを利用する Action | 高 |
| `respond_to` による分岐 | 明示的 render / redirect を持つ Action | 高 |
| 独自フラグ | 既存 format 分岐との衝突を避けたい場合 | 条件付き |
| Controller Concern | 共通判定・エラー形式・アクセス制御 | 補助 |
| HTML Parser | JSON 化できない Action | 暫定 |
| Headless Browser | HTTP Client で再現困難な操作 | 最終手段 |

`format=json` または `Accept: application/json` を第一候補とする。ただし、既存の format 判定が業務動作に影響する場合は `_migration_api=true` 等の専用フラグを検討する。フラグは認証手段ではない。

### 6.2 参照系：JSON View

既存 Controller が暗黙的レンダリングを利用している場合、JSON View の追加のみで対応できる可能性がある。

```ruby
# 既存 Controller（変更なし）
def index
  @orders = Order.where(status: params[:status])
end
```

```ruby
# app/views/orders/index.json.jbuilder
json.orders @orders do |order|
  json.id order.id
  json.status order.status
end
```

```http
GET /orders?status=active&format=json
```

Jbuilder の導入可否、ルートの format 制約、既存 Filter を確認する。

### 6.3 更新系：レスポンスのみ分岐

```ruby
def create
  @order = Order.new(order_params)
  if @order.save
    respond_to do |format|
      format.html { redirect_to orders_path }
      format.json { render :create, status: :created }
    end
  else
    respond_to do |format|
      format.html { render :new }
      format.json { render :errors, status: 422 }
    end
  end
end
```

上記は概念例。既存 HTML のステータス、Flash、早期 return、例外処理を維持する。業務ロジックの抽出や再実装は行わない。Controller ファイルへの変更が一切許されない場合、明示的 redirect 等を持つ Action の JSON 化はこの方式では成立しないため、個別の許可または暫定 Adapter が必要になる。

### 6.4 JSON 契約

既存画面・操作に対応する Screen-oriented API として必要な情報を返す。

```json
{
  "data": {"orders": [], "statuses": []},
  "pagination": {"page": 1, "total_pages": 10},
  "permissions": {"create": true, "edit": true, "delete": false},
  "errors": []
}
```

公開フィールドは明示的に列挙し、ActiveRecord の全属性を無条件に返さない。表示用 permissions は実際のサーバー側認可の代替にしない。View / Helper に存在する表示条件や業務処理も調査し、必要な結果を契約に含める。

## 7. Legacy HTTP Adapter

新アプリケーションの Infrastructure 層に旧 Rails 依存を閉じ込める。

| 責務 | 内容 |
|---|---|
| Request Builder | URL、Method、ネストしたフォームパラメータ、multipart、`_method` |
| Session Manager | ユーザー単位の Cookie Jar、期限、再認証、Logout |
| CSRF Handler | 既存トークンの取得・更新・送信 |
| Response Mapper | JSON、エラー、Redirect を新 DTO に変換 |
| Transport | TLS、Timeout、接続管理、許可済み接続先 |
| Observability | Request ID、遅延、失敗率、監査ログ |

```go
type OrderService interface {
    Find(ctx context.Context, id string) (Order, error)
    Create(ctx context.Context, input CreateOrderInput) (OrderResult, error)
}
```

初期は Legacy Adapter、移植後は Native Implementation を注入する。旧 Rails のパラメータやレスポンス構造を UI / UseCase に漏らさない。Adapter に新しい業務ロジックを追加しない。

### 実行可能 HTTP 契約の例

```yaml
id: LEGACY-ORDER-CREATE
usecase: UC-ORDER-001
session: required
preflight:
  method: GET
  path: /orders/new
  extract:
    csrf_token:
      selector: 'input[name="authenticity_token"]'
      attribute: value
request:
  method: POST
  path: /orders
  query:
    format: json
  content_type: application/x-www-form-urlencoded
  params:
    authenticity_token: ${csrf_token}
    order[customer_id]: ${input.customer_id}
    order[quantity]: ${input.quantity}
response:
  success: {status: 201, schema: OrderResult}
  validation_error: {status: 422, schema: ValidationErrors}
side_effects: [order_created]
related_tests: [TC-ORDER-001, TC-ORDER-002]
```

CSRF の取得方法は実環境に合わせる。固定 Cookie や記録済みトークンの再利用ではなく、実行時に正規の認証・セッション手順で取得する。

## 8. セキュリティ・運用

- ユーザーごとの認証主体と既存 Rails の認可を維持する。共通管理者アカウントでの代理実行は避ける。
- JSON 出力は許可されたクライアント・操作に限定する。内部ネットワークだけに依存せず認証・認可を行う。
- 新旧セッションの紐付け、失効、ログアウト、SSO / MFA の連携を検証する。
- CSRF 保護を無効化しない。Cookie・トークンをログや仕様資産に残さない。
- 更新系リクエストの無条件リトライは禁止する。タイムアウト時は実行結果不明として扱い、照会や冪等性の仕組みを検討する。
- Redirect の追従先を制限し、認証情報の外部送信を防ぐ。
- 新旧 Request ID を関連付け、障害時の追跡を可能にする。

## 9. テスト戦略

| テスト | 目的 |
|---|---|
| Characterization | 既存の振る舞いを固定 |
| Request Replay | 既存 HTTP 操作の再現性 |
| HTML / JSON Parity | 出力形式変更による業務結果の差異検出 |
| Contract | JSON スキーマ、正常・異常系、権限 |
| Differential | Legacy と Native の業務結果比較 |
| Visual Regression | 新旧 UI の表示・構造・操作の比較 |
| Migration / Rollback | データ移管、切替、復旧の検証 |

比較対象は HTTP ステータス（契約に応じて）、検索結果と順序、集計値、Validation、認可、DB の業務上の状態、Job、メール、外部副作用。HTML と JSON のバイト一致は要求しない。時刻、ID、ランダム値は意味を損なわない範囲で正規化する。

更新系比較は独立した初期データ・隔離環境で実行する。本番で新旧の更新処理を同時実行しない。意図的な仕様変更と既存不具合は別途記録し、差分を承認する。

## 10. 仕様リポジトリ

```text
migration/
├── legacy/                  # routes, schema, 基準コミット
├── specifications/
│   ├── legacy_http/         # 実行可能HTTP契約
│   ├── api/                 # OpenAPI
│   ├── usecases/
│   ├── screens/
│   ├── transitions/
│   ├── business_rules/
│   ├── permissions/
│   └── data_models/
├── artifacts/
│   ├── screenshots/
│   ├── dom/
│   ├── aria/
│   ├── har/
│   └── diagrams/            # screen_inventory.svg, transitions.svg
├── tests/
│   ├── characterization/
│   ├── replay/
│   ├── contracts/
│   ├── differential/
│   └── visual/
├── tools/                   # extractor, crawler, generator, coverage
├── reports/
├── decisions/               # known_bugs, intentional_changes, ADR
└── migration.yaml
```

Spec ID は UC（UseCase）、API / LEGACY（契約）、SCR（画面）、TRN（遷移）、BR（業務ルール）、PERM（権限）、DB（データ）、TC（テスト）を用いる。課題管理とは分離する。観測証拠には基準コミット、テストケース、ロール、データ条件を付与し、観測済み・推定・承認済みを区別する。

AI Agent には承認済み業務仕様、契約、受入テスト、画面構造、画像の順で参照させる。旧コードは不明な仕様の調査に利用し、機械的な翻訳を主軸にしない。

## 11. 移行状況と切替管理

```yaml
features:
  order_list:
    actions: [orders#index]
    specification: verified
    json_contract: verified
    ui: native
    implementation: legacy
    data_owner: legacy
    tests: passed
  order_create:
    actions: [orders#create]
    specification: observed
    json_contract: pending
    ui: legacy
    implementation: legacy
    data_owner: legacy
    tests: pending
```

Action 単位で仕様抽出・JSON 化の進捗を集計し、UseCase 単位で業務移行の完了を判定する。Feature Flag / DI により実装先を切り替える。更新系の切戻しはデータ所有権・整合性・復旧手順が成立する場合に限る。

推奨順序は共通レイアウト、一覧・詳細・検索、集計画面、登録・編集画面、単純 CRUD、複雑な業務ルール、状態遷移・Transaction、バッチ・Job、データ所有権移管。認証連携は初期から必要であり、認証基盤そのものの置換は後工程とする。

## 12. 最初の PoC

一つの業務機能を選び、一覧・詳細・登録・入力エラー・権限エラーを含む縦断的な検証を行う。

- [ ] Rails Routes、既存テスト、基準データを確定
- [ ] System Test を実行し、HTTP 通信とカバレッジを取得
- [ ] Playwright で画面画像、DOM、遷移を取得
- [ ] 画面一覧 SVG、遷移図 SVG、HTTP 契約を生成
- [ ] 参照系の JSON View と更新系のレスポンス分岐を試作
- [ ] HTML / JSON の業務結果、権限、副作用の等価性を確認
- [ ] Legacy HTTP Adapter と新 UI を構築
- [ ] 新旧 UI の受入テスト、障害・切戻しを検証
- [ ] 工数、未対応 Action、認証上の制約を記録し次の対象を決定

PoC の成功条件は、既存業務ロジックを移植せず、旧 Rails の正規の認証・認可を維持した状態で新 UI から対象業務を実行できること。

## 13. ツール選定

| 領域 | 候補 |
|---|---|
| Rails 解析 | Ruby、Rails Routes、Prism / Parser |
| テスト | RSpec / Minitest、既存 Capybara / Selenium |
| カバレッジ | SimpleCov |
| API 契約 | OpenAPI、rswag、YAML |
| ブラウザ探索 | Playwright / TypeScript |
| 図・画像生成 | Graphviz、Mermaid、HTML、PNG、SVG |
| 自動化 | Ruby / TypeScript を中心に開始、必要に応じ Go CLI |

初期から多言語の独立ツール群を構築する必要はない。既存 Rails 解析、ブラウザ解析、共通仕様の三要素から始める。

## 14. リスク・未確定事項

| リスク | 対策 |
|---|---|
| Controller の JSON 化で既存分岐が変わる | HTML 回帰テスト、Action 単位の適用 |
| View / Helper に隠れた業務ルール | 静的解析と動的比較 |
| 認証・Session 連携が困難 | PoC で優先検証、必要時に限定的 Bridge |
| 未観測の業務仕様 | 未検証として管理、担当者確認 |
| Adapter の恒久化 | 削除条件を機能移行の完了基準に含める |
| 新旧データ不整合 | 単一書き込み責任、照合、復旧手順 |
| 旧 Rails の脆弱性・障害 | 到達経路の制限、更新可能性の評価、監視 |

Rails のバージョン、認証方式、画面数、テスト品質、Controller の変更許容範囲、JSON 化可能な Action の割合、移行先言語は未確定。実コードの調査は未実施であり、本書のコード・YAML・図は設計例である。期間・工数は PoC の実績から見積もる。JSON 出力の追加が許容されるという仮定が成立しない場合は、該当 Action の移行方式を再評価する。

## 15. 結論

既存 Rails を暫定的な業務処理エンジンとして維持し、既存リクエストの再現と最小限の JSON 出力追加によって UI を先行移行する。その後、復元した仕様とテストを基準に業務ロジック・データ所有権を段階的に置換する。

最終成果物は新アプリケーションだけではなく、将来の再移行にも利用できる仕様リポジトリ、画面画像、画面遷移図、実行可能な契約、受入テストである。
