# Clean Architectureと静的型付け・動的型付け言語

## 1. 基本方針

Clean Architectureの本質は、レイヤー数やInterfaceの数ではなく、依存関係を内側に向け、業務ルールを外部技術から独立させることにある。

Go（静的型付け）とRuby/Rails（動的型付け）では、同じ設計思想を異なる粒度で実装することを推奨する。

- Go：型と明示的な契約によって構造的安全性を確保する。
- Ruby：責務分離、Duck Typing、契約テストによって簡潔さと整合性を両立する。
- 共通：業務仕様の所在、依存方向、コンポーネント境界を明確にする。

## 2. 言語特性との相性

| 評価軸 | Go | Ruby |
|---|---|---|
| 境界の契約 | 型・Interface | Duck Typing・契約テスト・任意の型検査 |
| 依存性逆転 | Interfaceによる明示 | 注入と振る舞いの契約 |
| DTO | struct | Data.define・キーワード引数 |
| リファクタリング | コンパイル時検査＋テスト | テスト＋静的解析 |
| 業務ロジックの表現 | 明示的 | 簡潔に表現しやすい |
| 抽象化のコスト | 型定義・変換・ファイル増加 | 追跡負荷・間接参照の増加 |
| 構造の維持 | パッケージ・型・CI | 名前空間・規約・CI |

静的型付けは契約の構造を検査できるが、業務上の意味や依存方向まで自動保証するわけではない。動的型付けも適切な検査を導入すれば強い境界を維持できる。

## 3. コンポーネント構成

| コンポーネント | 責務 | Go | Ruby |
|---|---|---|---|
| Controller / Handler | HTTP入出力 | Handler | Controller |
| Presenter | 外部向け出力変換 | 必要に応じて | Serializer等 |
| UseCase | 業務処理の調整 | struct / function | class / method |
| Input Port | 呼び出し契約 | 必要時のみInterface | 原則メソッドで代替 |
| Output Port | 外部依存の契約 | 利用側Interface | Duck Typing、必要時RBS |
| Input DTO | 入力データ | struct | キーワード引数 / Data |
| Output DTO | 出力データ | struct | Data.define |
| Entity | 業務上の状態・振る舞い | struct + method | Plain Ruby Object |
| Value Object | 値と不変条件 | 独自型・struct | Data / 独自class |
| Domain Service | Entityに属さない業務ルール | 必要時 | 必要時 |
| Repository | ドメインの永続化・復元 | Interface + 実装 | 具象実装＋契約テスト |
| Query / DAO | 検索・集計・SQL | 必要時 | 必要時 |
| Mapper | 境界間の変換 | 必要時 | 必要時 |
| Composition Root | 依存の組み立て | main等 | Factory / 初期化処理等 |

DI Containerはどちらも原則不要。InterfaceやDTOを全コンポーネントに機械的に追加する必要はない。

### 依存関係（ソースコード上）

```mermaid
flowchart TD
    H[Controller / Handler] --> U[UseCase]
    U --> D[Domain]
    U --> P[Output Port]
    R[Repository Adapter] -.-> P
    R --> D
    C[Composition Root] --> H
    C --> U
    C --> R
```

RubyではOutput Portを独立した型として宣言せず、UseCaseが要求する振る舞いとして表現できる。実行時にはUseCaseから注入されたRepositoryを呼ぶが、UseCaseは具体的なDB実装を参照しない。

## 4. Goの推奨構成

業務コンポーネントを最上位とし、その内部に技術的レイヤーを配置する。

```text
cmd/server/main.go
internal/order/
├── domain/
│   ├── order.go
│   ├── money.go
│   └── policy.go
├── application/
│   ├── create_order.go
│   ├── create_order_test.go
│   ├── dto.go
│   └── port.go
├── infrastructure/
│   ├── mysql_repository.go
│   └── mysql_dao.go
└── presentation/
    ├── handler.go
    └── response.go
```

### UseCaseの実装例

```go
type OrderRepository interface {
    Save(ctx context.Context, order *domain.Order) error
}

type CreateOrderInput struct {
    CustomerID string
    Amount int64
}

type CreateOrderOutput struct {
    OrderID string
}

type CreateOrder struct {
    repository OrderRepository
}

func NewCreateOrder(repository OrderRepository) *CreateOrder {
    return &CreateOrder{repository: repository}
}

func (uc *CreateOrder) Execute(ctx context.Context, input CreateOrderInput) (CreateOrderOutput, error) {
    order, err := domain.NewOrder(input.CustomerID, input.Amount)
    if err != nil {
        return CreateOrderOutput{}, err
    }
    if err := uc.repository.Save(ctx, order); err != nil {
        return CreateOrderOutput{}, err
    }
    return CreateOrderOutput{OrderID: order.ID}, nil
}
```

Interfaceは原則として利用側が必要とする最小限の振る舞いを定義する。UseCase自体のInterfaceは、差し替えなどの必要性がある場合に追加する。

## 5. Ruby / Railsの推奨構成

DomainとApplicationの責務は区別するが、小規模な機能では物理的に分離しなくてもよい。

```text
app/
├── controllers/orders_controller.rb
├── components/orders/
│   ├── create_order.rb
│   ├── order.rb
│   ├── money.rb
│   ├── policy.rb
│   └── result.rb
├── repositories/order_repository.rb
├── queries/order_query.rb
└── models/order_record.rb
spec/
├── components/
├── repositories/
└── requests/
```

これはRailsの標準ディレクトリと業務コンポーネントを併用するハイブリッド構成である。独立性をさらに高めたい場合は、RepositoryやQueryも業務コンポーネント内に移し、必要に応じて内部レイヤーを設ける。

### UseCaseの実装例

```ruby
module Orders
  CreateOrderResult = Data.define(:order_id)

  class CreateOrder
    def initialize(repository:)
      @repository = repository
    end

    def call(customer_id:, amount:)
      order = Order.new(customer_id:, amount:)
      @repository.save(order)
      CreateOrderResult.new(order_id: order.id)
    end
  end
end
```

Repositoryは`save`を実装するオブジェクトとして注入する。保存失敗時には例外を送出する等の契約を定め、テストで検証する。Data.defineはRuby 3.2以降で利用でき、属性構造を固定するが属性の型や深い不変性を保証しない。

## 6. コンポーネント粒度

| 設計対象 | Go | Ruby |
|---|---|---|
| 入力契約 | Input DTOを必要に応じ独立 | キーワード引数に統合可能 |
| UseCase | 明示的な型または関数 | 具象クラス・メソッド |
| Repository契約 | Interface | Duck Typing＋契約テスト |
| 出力契約 | Output DTO | Data.define |
| Domain | 独立したパッケージを推奨 | 独立した責務、配置は規模に応じる |

省略すべきなのは形式的な抽象化であり、業務上の責務分離ではない。

## 7. Layer FirstとComponent First

```text
Layer First                  Component First
presentation/               order/
  order/                       presentation/
  payment/                     application/
application/                  domain/
  order/                       infrastructure/
  payment/                  payment/
domain/                        presentation/
  order/                       application/
  payment/                     domain/
infrastructure/               infrastructure/
```

| 評価軸 | Layer First | Component First |
|---|---|---|
| 技術的責務の探索 | 容易 | 比較的容易 |
| 業務仕様の探索 | 分散しやすい | 局所化しやすい |
| 機能単位の変更 | 複数階層に波及 | 局所化しやすい |
| AI Agentへのコンテキスト提供 | 広範囲になりやすい | 局所化しやすい |

長期運用する業務システムでは、両言語ともComponent Firstを基本とする。ただし、業務コンポーネント間の公開APIと依存規約も必要であり、ディレクトリ分割だけでは独立性を保証できない。

## 8. ドメインの複雑さによる使い分け

| 複雑さ | Go | Ruby / Rails |
|---|---|---|
| 単純CRUD | Handler + DBアクセス | Controller + ActiveRecord |
| 軽量な業務処理 | UseCase + Repository | UseCase + AR Adapter |
| 中規模業務仕様 | Domain + UseCase + Port + Repository | Domain + UseCase + Repository + Data |
| 複雑な業務仕様 | Clean Architecture + DDD | Clean Architecture + DDD（必要な境界を明示） |
| 外部システム連携 | Interface + Adapter | Adapter + 契約テスト + 必要な型検査 |

単純なCRUDまで厳格なClean Architectureに統一すると過剰設計になり得る。複雑なRubyドメインでは、Goと同等の物理的レイヤー分割が適切な場合もある。

## 9. RailsにおけるActiveRecordとSQL

ActiveRecordをそのままDomain Entityにすると、厳格なClean Architectureにおけるフレームワーク非依存性は失われる。単純CRUDではそのトレードオフを許容し、複雑な業務処理では分離する。

| コンポーネント | 責務 |
|---|---|
| Controller | HTTP入出力 |
| UseCase | 業務処理の順序・トランザクション境界の調整 |
| Domain | 業務ルール・状態遷移・計算 |
| Repository | Domain Entityの永続化・復元 |
| Query / DAO | SQL発行・検索・集計 |
| DTO / Data | 境界間のデータ受け渡し |
| ActiveRecord | DBアクセス・永続化 |

SQL直書き中心の既存Railsシステムでは、まずSQLの責務をQuery/DAOに集約し、結果を明示的なDataへ変換することが有効。業務ルールに該当する条件はUseCase・Domainに集約するか、SQLで実行する必要がある場合はその仕様をテスト等で明示する。

### 読み取りと書き込みの分離

```mermaid
flowchart TD
    C[Controller] --> W[Command UseCase]
    W --> D[Domain]
    W --> P[Repository Port]
    R[Repository / ActiveRecord] -.-> P
    R --> DB[(Database)]
    C --> Q[Query UseCase]
    Q --> QP[Query Contract]
    A[SQL / DAO Adapter] -.-> QP
    A --> DB
    Q --> DTO[Read DTO / Data]
```

読み取り専用の検索や集計では、Domain Entityへの変換は不要であり、Query AdapterからRead DTOを返せる。厳格な依存規則を採用する場合は、Query UseCaseも具象DAOではなく内側で定義する契約に依存する。

## 10. 認知負荷とAI Agent Coding

Goは型による契約の探索、変更箇所の特定、コンパイルによる高速なフィードバックに強みがある。Rubyは業務ロジックを簡潔に表現しやすい一方、動的な呼び出しや無構造なHashは契約の探索負荷を増やし得る。

### Rubyでの推奨事項

- コンポーネント境界では無構造なHashより固定属性のDataを優先する。
- UseCaseの引数はキーワード引数で明示する。
- 業務ロジックで過度なメタプログラミングを避ける。
- 外部依存には契約テストを設ける。
- Spec IDとUseCaseを対応付ける。
- 必要な境界にRBS・Steep等を導入する。
- 依存規約をCIで検証する。

### 両言語共通の推奨事項

- 業務機能単位でコードとテストを局所化する。
- 公開契約、エラー処理、業務不変条件を明示する。
- UseCaseの仕様とテストを近接させる。
- 不要な抽象化や単純な委譲だけのレイヤーを増やさない。

AIのトークン消費や修正成功率については、実測なしに言語間の優劣を断定できない。コード量だけでなく、探索範囲、契約の明示性、テストの品質も評価する必要がある。

## 11. 結論

| 設計方針 | Go | Ruby |
|---|---|---|
| 基本思想 | 契約重視のClean Architecture | 責務重視の軽量Clean Architecture |
| 最上位の分割 | 業務コンポーネント | 業務コンポーネント |
| レイヤー | 物理的・論理的分離 | 論理的分離を基本に必要時物理分離 |
| 抽象化 | 利用側Interface | Duck Typing・必要時型検査 |
| データ契約 | struct | Data・キーワード引数 |
| 整合性保証 | コンパイラ＋テスト＋CI | テスト＋静的解析＋CI |
| 最適化対象 | 構造的安全性 | 可読性・認知負荷・記述量 |

Goでは構造を明示することで複雑さを制御する。Rubyでは不要な形式的構造を取り除くことで複雑さを制御する。どちらも業務仕様の所在、責務、依存方向は厳格に管理する。

※ 本文はGoとRuby/Railsを代表例とした設計上の推奨であり、すべての静的・動的型付け言語に一律に適用される規則ではない。比較は定性的な設計評価であり、実測に基づく性能評価ではない。コードは構成を示す抜粋で、単独で実行できる完全な実装ではない。
