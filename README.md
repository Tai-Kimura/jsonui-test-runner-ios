# JsonUITestRunner for iOS

XCUITestベースのJsonUI用テストランナー。

## インストール

### Swift Package Manager

`Package.swift` に依存を追加:

```swift
dependencies: [
    .package(url: "https://github.com/Tai-Kimura/jsonui-test-runner-ios", from: "1.0.0")
],
targets: [
    .testTarget(
        name: "YourAppUITests",
        dependencies: ["JsonUITestRunner"]
    )
]
```

または、Xcodeで:
1. File > Add Package Dependencies
2. URLを入力: `https://github.com/Tai-Kimura/jsonui-test-runner-ios`
3. UITestターゲットに追加

## 使い方

### 基本的な使い方

```swift
import XCTest
import JsonUITestRunner

class LoginUITests: XCTestCase {

    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // ハーネスのキーは入れてよい。app.launch() は呼ばない（runner が起動する）。
        app.launchEnvironment["UITEST_API_BASE_URL"] = "http://127.0.0.1:8790"
    }

    func testLoginScreen() throws {
        var config = TestRunnerConfig()
        config.runnerLaunchesApp = true
        // テストJSONをバンドルから読み込み
        let result = try runJsonUITest(
            resourceName: "login.test",
            bundle: Bundle(for: type(of: self)),
            app: app,
            config: config
        )

        // 結果を確認
        XCTAssertTrue(result.allPassed, "Failed cases: \(result.failedCount)")
    }
}
```

### テストJSONをインラインで使用

```swift
func testWithInlineJSON() throws {
    let json = """
    {
        "type": "screen",
        "source": { "layout": "layouts/login.json" },
        "metadata": { "name": "login_test" },
        "cases": [
            {
                "name": "初期表示確認",
                "steps": [
                    { "assert": "visible", "id": "email_input" },
                    { "assert": "visible", "id": "password_input" }
                ]
            }
        ]
    }
    """.data(using: .utf8)!

    let result = try runJsonUITest(json: json, app: app)
    XCTAssertTrue(result.allPassed)
}
```

### カスタム設定

```swift
func testWithCustomConfig() throws {
    var config = TestRunnerConfig()
    config.screenshotOnFailure = true
    config.defaultTimeout = 10.0

    let result = try runJsonUITest(
        resourceName: "login.test",
        bundle: Bundle(for: type(of: self)),
        app: app,
        config: config
    )

    // 詳細な結果を確認
    for caseResult in result.caseResults {
        if !caseResult.passed {
            print("Failed: \(caseResult.name)")
            print("Error: \(caseResult.error?.localizedDescription ?? "Unknown")")
        }
    }
}
```

失敗した case があってもファイルは止まらず、後ろの case もすべて走る（Android / Web と同じ）。`skip` / platform / responsive で外れる case は従来どおり自分の skipped 行になる。teardown の失敗行を除けば、結果の行数はファイルの case 数と一致する。2.0.0 で `continueOnFailure` は設定ごと無くなった（それまでは既定 false で最初の失敗で止まり、残りを skipped 行にしていた）。設定していた利用側は、その行を消せば 2.0.0 で compile が通る。

flow の結果は 1 行で、`testName` は flow の `metadata.name`、`caseName` は常に `"flow"`（Android / Web と同じ。スクリーンショット等の artifact 名の case 部分も `flow`）。

### ViewModel状態の検証（`state`）と initialState

1.15.0 から、ハーネスは何も渡さなくてよい。SwiftJsonUI ≥ 10.30.0 と同じ列車の jsonui-cli で生成した画面は、
自分の Data を「state ブリッジ」（アクセシビリティ要素 `__state_<screenId>` の value）に出す。
`state` アサーションと `when.state` は、既定でその `data` を path でたどる。

- 読む画面: screen test はテスト対象画面（`source.layout` の screen id）。flow は step の `screen`、無ければ直前に名前が出た画面。flow から参照した case は、参照先ファイルの画面。
- ブリッジが無い（画面がまだ出ていない、またはライブラリが古い）ときは auto-wait の中で待ち、timeout でその理由を出す。32KB を超えたブリッジ（`{"truncated": …}`）は即失敗する。
- アプリのプロセスはテストランナーと別なので、ViewModel を直接読む provider は書けない。それでも独自の provider を渡したい場合は、`createRunner(app:stateProvider:)` で渡せば、そちらを優先する。

`initialState`（ファイル単位、case 単位は `caseIsolation: "reopen"` のとき、flow は `viewModels`）は、起動時に launch environment `JSONUI_TEST_INITIAL_STATE` で渡る。
画面が最初に表示されたときに一度だけ Data に入り、ブリッジに受領（applied / rejected）が出る。
runner は `screenReadyTimeout`（既定 15 秒）のあいだ受領を待つ。受領が無い、または rejected がある場合は、その case を `setup` の失敗にする。
キーは Data 名だけ、値は Data の class に合う JSON だけが入る（仕様: jsonui-test-runner `specs/2026-07-08-advanced-test-features.md` §10）。

```swift
var config = TestRunnerConfig()
config.screenReadyTimeout = 20.0   // 受領を待つ時間（既定 15 秒）
```

### アプリの起動は runner に任せる（`runnerLaunchesApp`、2.7.0〜）

`config.runnerLaunchesApp = true` にして、ハーネスは `app.launch()` を呼ばない。runner が 1 メソッドに 1 回だけ起動する。

- screen test（`caseIsolation: "shared"`）と flow: 最初の case の前に 1 回。ファイルに `launch`・`mocks`・`initialState` があればそれを載せて（mocks は起動の前に当てる）、無ければそのまま起動する。
- `caseIsolation: "reopen"`: 今までどおり case ごとに起動する（ファイルの前には起動しない）。
- ハーネスが `app.launchEnvironment` に入れたキー（`UITEST_*` など）はそのまま起動に載る。向きは起動の後、setup の前に当てる（今までと同じ）。

既定の `false` は前の約束のまま: ハーネスが先に `app.launch()` を呼び、ファイルに `launch`・`mocks`・`initialState` があると runner がもう一度起動する（mocks を起動の前に当て、payload を起動に載せるため。runner は自分が起こしていない起動を使い回せない）。そのファイルは 1 メソッドに 2 回起動する。
`runnerLaunchesApp = true` のまま `app.launch()` も呼ぶと、どのファイルも 2 回起動する。

今のホストを書き換える手順:

1. テストのメソッド（または `setUpWithError`）から `app.launch()` を消す。`app.launchEnvironment[...] = ...`（`UITEST_*` など）と `XCUIDevice.shared.orientation` の設定はそのまま残す。
2. runner に渡す config に `config.runnerLaunchesApp = true` を足す（`JsonUITestRunner(app:config:)` でも `runJsonUITest(…, config:)` でも同じ）。
3. runner を直接作るなら `testCase: self` も渡す（`JsonUITestRunner(app: app, config: config, testCase: self)`）。step に割り込んだ OS のダイアログの題名が、失敗の文に出るようになる。`runJsonUITest` は自分で渡すので要らない。

`run` を呼ぶ前に、ホストが自分でアプリの画面を触る（要素を探す・タップする）なら、そのホストは false のまま（先に `app.launch()`）にする。

### 起動の環境変数（runner が持つキー）

runner は `JSONUI_TEST_CLEAR_STATE` / `JSONUI_TEST_ARGS` / `JSONUI_TEST_PERMISSIONS` / `JSONUI_TEST_INITIAL_STATE` の 4 つを持つ。
起動のたびに 4 つとも消してから、その起動の分を設定し直す。前のファイルの `launch` は次のファイルの起動に残らない。
ハーネスが自分で `app.launchEnvironment` に入れたほかのキーには触らない。

### `launch.permissions` は iOS ではアプリが読まないと何も起きない

iOS の runner は、XCUITest の中から OS の許可を与えることも外すこともできない。`launch.permissions` は `JSONUI_TEST_PERMISSIONS` に入れて渡すだけ。Android（許可を与える・拒否を確かめる）や web（許可を与える・消す）と違い、**アプリがこの値を読まなければ何も変わらない**。読まないアプリでは、OS の許可のダイアログ（通知・トラッキングなど）がいつでも出て、step のタップを横取りする。

- 値の形: 許可の名前から `allow` / `deny` / `unset` への JSON（キーは並べ替え済み）。名前は `camera`・`microphone`・`location`・`notifications`・`photos`・`contacts`・`calendar`・`bluetooth`。

  ```
  JSONUI_TEST_PERMISSIONS={"notifications":"deny"}
  ```

- アプリの側は、起動の時にこの値を読み、値のある許可は OS に頼まない（`allow` は許された時の、`deny` は断られた時のふるまいをする）。中立の例:

  ```swift
  enum TestPermissions {
      static let values: [String: String] = {
          guard let raw = ProcessInfo.processInfo.environment["JSONUI_TEST_PERMISSIONS"],
                let data = raw.data(using: .utf8),
                let map = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
          return map
      }()
  }

  func requestNotificationsIfNeeded(completion: @escaping (Bool) -> Void) {
      if let declared = TestPermissions.values["notifications"], declared != "unset" {
          completion(declared == "allow")   // テストの中: OS のダイアログを出さない
          return
      }
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
          completion(granted)
      }
  }
  ```

- 起動の時に許可のダイアログを出すアプリのテストは、そのファイルの `launch.permissions` にその許可を書く。

step の間に OS のダイアログが処理されると、その step が失敗した時の文に「— during this step an OS alert was handled: '<題名>'.」が足される（2.7.0〜。事実だけで、それが失敗の原因だとは言わない。`runJsonUITest` か、`JsonUITestRunner(app:config:testCase: self)` で XCTestCase を渡した時）。runner は題名を控えるだけで、閉じる・押す・やり直すはしない。ハーネスの `addUIInterruptionMonitor` と XCTest の既定の処理はそのまま動き、合否も変わらない。

### 進捗レコード（`jui viz` が読む）

runner は実行中の進捗を 1 行 1 JSON（jsonui-test-runner `schemas/progress.schema.json`）で unified logging に出す。
subsystem `com.jsonui.testrunner`、category `progress`、info、public。常に出る（verbose とは無関係）。出力の失敗は結果を変えない。

```bash
xcrun simctl spawn <udid> log stream --style ndjson --level info \
  --predicate 'subsystem == "com.jsonui.testrunner" AND category == "progress"'
```

- `run(screenTest:)` / `run(flowTest:)` の 1 回が 1 run（`run_start` … `run_end`）。`run_end` の件数は results.json と同じ数え方。
- case は試行ごとに `case_start` / `case_end`（`attempt` 1, 2, …）。実行されなかった case は `attempt: 0` の `case_end`（skipped）1 行だけ。setup や起動の失敗の行、`teardown` の行も 1 組出る。
- `test` / `case` は results.json の testName / caseName と同じ。`file` は `TestLoader` が読んだファイルの、読んだ root（bundle の resources、`loadAll` のディレクトリ）からの相対パス。コードで組んだテストや inline JSON は `"inline"`。

### 結果ファイル（`resultsPath` と既定の置き場所）

`config.resultsPath` を設定すると、従来どおりそのパスに results JSON（jsonui-test-runner `schemas/results.schema.json`）を書く。run のたびに同じファイルを上書きし、キーも従来と同じ（`run` / `app` / `file` は足さない）。このとき既定の置き場所には何も書かない。

`resultsPath` を設定しないときは、run（`run(screenTest:)` / `run(flowTest:)` の 1 回）ごとに新しいファイルを 1 本、既定のフォルダに書く。古い run のファイルは上書きしない。`jui viz` が過去の run として読む。

```
<base>/ios/<app>/<UTC yyyyMMdd'T'HHmmss.SSS'Z'>-<run>-<fileKey8>.json
```

- `<base>`: ホストの `$JSONUI_TEST_RESULTS_DIR`（絶対パスのときだけ）、無ければ `~/.local/state/jsonui-test/results`（ホームはシミュレータが渡す `SIMULATOR_HOST_HOME`）。`XDG_STATE_HOME` は見ない（シミュレータからホストの値が見えないため）。
- `JSONUI_TEST_RESULTS_DIR` はホスト側の変数。iOS ではテストプロセスに届かないので、xcodebuild に `TEST_RUNNER_` を付けて渡す: `TEST_RUNNER_JSONUI_TEST_RESULTS_DIR=/abs/path xcodebuild test …`。Android の端末側には効かない（端末内の固定の場所に書く）。
- `<app>`: UI テストランナーの bundle id（`<UITest の bundle id>.xctrunner`）。`[A-Za-z0-9._-]` 以外の文字は `_` に置き換える。ファイルの中の `"app"` は置き換える前の値。
- `<run>`: その run の進捗レコードと同じ run id。ファイルには既存の内容に加えて、トップレベルの `"run"` / `"app"` と `suites[0].file`（進捗レコードの `file` と同じ文字列）が入る。
- 書き込みは同じフォルダの `.<name>.tmp` に書いてから rename する（読み手が書きかけのファイルを見ることはない）。
- `<fileKey8>` は、その run のテストファイル（`suites[0].file`）の UTF-8 の SHA-256 の先頭 8 桁。名前だけで、どのテストファイルの結果かが分かる。
- 書いた後、そのアプリのフォルダだけを整理する: **テストファイルごとの最新の 1 本は常に残す**（何日たっても、ほかのファイルを何回流しても消えない）。14 日と 500 本の規則は、それより新しい同じテストファイルの結果に置き換えられた古いもの（と、ファイル鍵の無い前の形の名前 `<時刻>-<run>.json`）にだけ当てる。形の合わないファイル、サブフォルダ、他のアプリのフォルダには触らない。規則と検体は jsonui-test-runner の `specs/vectors/results-prune.json`（3 つのドライバーと `jui viz` が写しを持つ）。
- 実機は対象外: シミュレータでないとき（または `SIMULATOR_HOST_HOME` が無いとき）は何も書かない。
- 書き込みの失敗はテストの結果を変えない。失敗の種類ごとにプロセスで 1 回だけ注意を出す。

## テストJSONファイルの配置

1. テストJSONファイルを作成 (例: `login.test.json`)
2. UITestターゲットの "Build Phases" > "Copy Bundle Resources" に追加
3. テストコードで `Bundle(for: type(of: self))` を使って読み込み

`TestLoader.loadAll(from:)`（`loadAllFromBundle` も同じ）は対象の `*.test.*.json` を全部試し、読めないファイルが 1 本でもあれば、失敗したパスと理由を全部並べたエラー（`TestLoaderError.unreadableFiles`）を 1 回だけ throw する。警告を出して飛ばすことはしない。

## 要素の特定

JsonUIの `id` 属性が `accessibilityIdentifier` としてマッピングされます:

```json
// Layout JSON
{
  "class": "TextField",
  "id": "email_input",
  "properties": { ... }
}
```

```json
// Test JSON
{ "action": "tap", "id": "email_input" }
```

## 対応アクション

| アクション | 説明 |
|-----------|------|
| `tap` | タップ |
| `doubleTap` | ダブルタップ |
| `longPress` | 長押し |
| `input` | テキスト入力 |
| `clear` | 入力クリア |
| `scroll` | スクロール |
| `swipe` | スワイプ |
| `waitFor` | 要素出現待機 |
| `wait` | 固定時間待機 |
| `back` | 戻る |
| `screenshot` | スクリーンショット |
| `setSliderValue` | Slider を値に置く（2.3.0〜、下の「Slider」） |
| `moveItem` | 並べ替えられる Collection の行を長押しでつかみ、ドラッグで並べ替える（2.4.0〜、下の「行の並べ替え」） |

## 対応アサーション

| アサーション | 説明 |
|-------------|------|
| `visible` | 表示確認 |
| `notVisible` | 非表示確認 |
| `enabled` | 有効確認 |
| `disabled` | 無効確認 |
| `text` | テキスト検証 |
| `count` | 要素数検証 |
| `state` | ViewModel状態検証 |
| `value` | Slider の値の検証（2.3.0〜、下の「Slider」） |

### 行の並べ替え（`moveItem`、2.4.0。handle のずれは 2.5.0）

```json
{ "action": "moveItem", "id": "stops", "from": 0, "to": 2 }
{ "action": "moveItem", "id": "stops", "from": 3, "to": 0, "handle": "grip" }
```

- 指と同じ手の動きで行を動かす。行 `<id>_item_<from>`（`handle` があれば、その行の中の、その id の要素）を 1.0 秒押し、ゆっくり（`.slow`）`<id>_item_<to>` まで動かし、0.5 秒止めてから離す（`press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)`）。
- 離す所は、動かす行の中央が、下へは to の行の 3/4、上へは 1/4 の高さに来る所。指で言えば、その高さに、押した所と from の行の中央とのずれを足した所（2.5.0〜。規則は指でなく行の中央で読むので、handle が行の中央から外れていても、中央を押した時と同じ行に着く。handle が無ければずれは 0）。行の端では離さない（ライブラリの規則は、動かす行の中央が、下の行は上の端、上の行は下の端を越えたら越えたとする。iOS 27 の標準と同じ）。行の無い所で離すと、iOS 27 の reorderContainer は取り消すので、必ず行の上で離す。
- 2 つの行が画面にあり、行を scroll するリスト（行を含む一番小さい scroll view・table・collection view）の見えている範囲に全部ある事。押す所と離す所は、画面の上下の端から 100pt 以上、そのリストの見えている範囲の上下から 56pt 以上離れている事（ライブラリの自動 scroll の帯はリストの端から 48）。この端の規則は、リストがまだ scroll できる向きにだけ当てる（先頭と最後の行は、端でも動かせる）。iOS はリストの offset を読めないので、行から決める: 上は row 0 が無いか見えている範囲に全部は入っていない時、下は step の行から上へ数えて木にある最後の行が全部は入っていない時。弱い所は、隠れた header・footer を見ないこと。その時に scroll が起きても、手の動きの前に控えた、動かす範囲の外の行が動いていれば、『moveItem: the list scrolled during the drag …』で失敗する（別の行に黙って着かない）。canScrollDown を偽にする変異で、List が 71pt 動いてこの文で止まるのを確かめた。近いと、指を止めている間に List が自分で scroll し、行が to より先に着く（iOS 27.2・iPhone 17 の List と onMove で測った: 窓の下から 129pt で離すと to に着き、55pt では 2 つ先に着いた）。満たさない時は、何も動かさずに、行を名指して失敗する。from と to が同じ、section が 0 以外、同じ住所の要素が 2 つ以上（section が複数）、handle が見つからない時も同じ。
- 押す所と離す所の決め方は jsonui-test-runner の `specs/vectors/move-item.json`（`Tests/JsonUITestRunnerTests/Fixtures`）。端末の腕は `DeviceProbe` の `MoveItemOnDeviceTests`（SwiftUI の List と onMove、iOS 27.2 と 18.6 で通った）。
- SwiftJsonUI の並べ替え（`CollectionReorderRows`。iOS 27 以上は標準の reorderable、それより下と handle・locked の時はライブラリ製のドラッグ）での腕は `MoveItemLibraryOnDeviceTests`。SwiftJsonUI を繋いで生成した時だけ撃つ（繋がなければ理由を書いて skip）: `SWIFTJSONUI_PATH=/path/to/SwiftJsonUI ruby DeviceProbe/scripts/generate_project.rb`。繋ぐ・繋がないを切り替えたら、DerivedData は新しくする（古いものに SwiftJsonUI の module が残ると、繋がない生成でも import でき、link で落ちる）。SwiftJsonUI feature/collection-reorder 228b7e0（locked の行で hasLockedRows を渡す）で、iOS 27.2 と 18.6 の 3 本とも通った。今の頭 a28c757 は ci.yml の JSONUI_CLI_MANIFEST_REF だけが違い、Swift のコードは同じ。
- この手順は行を動かすだけ。並びの結果は、続く手順で行の文字か、アプリの state で確かめる。

### Slider（`setSliderValue`・`value`、2.3.0）

XCUITest には Slider の値を置く手段が無い。SwiftUI の Slider は指でしか動かない。そこで `setSliderValue` は、指と同じようにつまみを引いて値に置く（測った値は 2026-11-09、Xcode 27.2、iOS 27.2、iPhone 17）。

- `adjust(toNormalizedSliderPosition:)` は使わない。1〜10 で最大 0.73、0〜100 で 5.5 ずれ、ずれの分を足し引きして打ち直すと発散した。
- 引く時は、つまみの上から押し始め、約 10pt の取りこぼしを足した所まで引く。60pt より短い移動は、一度 60pt 離れてから戻る。端（min・max）は枠の外まで引いて、Slider に止めさせる。
- 置けた値は、許容に入れば成功。許容は `step` があれば step/2、無ければ範囲の 0.5%。測った誤差は範囲の 0.1% 以下だった（1〜10 で 0.006）。値の移動は 3 回まで。
- 置けた値は、成功でも失敗でもケースの warnings に残る（「setSliderValue 'id': landed at 9.003 (value 9, tolerance 0.5, 1 drag)」）。
- 範囲は accessibility からは読めない。`range` を書く。書かなければ、つまみを両端まで動かして読む（アプリにはその値が届く）。0〜1 と 0〜100 の Slider は値を「37%」で見せるので、端からは範囲が分からない。この時は `range` が要る。
- 範囲外の値や、`step` の刻みから外れる値は、つまみを動かす前に失敗する。文は Android・Web と同じで、端の値や近い 2 つの値を名指しする。

`value` は accessibility value を読む（「9.003」「1,000」、または「37%」を `range` で換算）。既定の許容は `tolerance`、無ければ step/2、無ければ範囲の 0.5% の順で決まる。このどれも無い時は失敗して、`range`・`step`・`tolerance` を書くよう求める。アプリが持つ（送る）値をちょうどで見るなら、bound の data を `state` で検証する。`readText` は今までどおり accessibility value の字を読む。

端末の腕は `DeviceProbe/` にある。SwiftUI の Slider の試験アプリと UITest で、xcodeproj は生成するので追跡していない。

```bash
ruby DeviceProbe/scripts/generate_project.rb
xcodebuild test -project DeviceProbe/DeviceProbe.xcodeproj -scheme DeviceProbe \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath DeviceProbe/build/dd
rm -rf DeviceProbe/build   # DerivedData と xcresult は使ったら消す
```

### `screen` の残り（2.1.2）

`screen` の検査は、他の画面の印が上にあるかを `isHittable` で聞く。ビューごと消える瞬間の印に当たると、XCUITest は答えずに「Failed to determine hittability … Activation point invalid and no suggested hit points based on element frame」をテストの失敗として記録し、テストを止める（continueAfterFailure に関係なく）。

- 率: 100 ms ごとに画面が消え続ける、きつい形で、`hittableScreens` が 5 回中 2 回、`assert: screen` が 5 回中 1 回（SwiftJsonUI ConformanceHost の ScreenMarkerShrinkProbeUITests、Xcode 27.2、iOS 26.3）。
- 公開 API に、失敗を記録せずに hittability を聞く方法が無い。`XCTExpectFailure` の中でもテストは止まる（測った）。そのため 2.1.2 では取り除いていない。2.1.1 にも同じ問いがあった。
- 2.1.2 では、こうして止められたテストが、次のテストを道連れにしない。2.1.1 では、次のテストの最初の画面検査で、ランナーが SIGSEGV（`swift_beginAccess`）で落ちることがあった。

数えてから index で引いた印が消えていた場合（「No matches found for Element at index N」）は、2.1.2 で直っている。

## API モック

`jsonui-test mock serve` のモックサーバーに向けて、空状態・エラー状態を決定的にテストできます。
アプリの向き先は `launch.arguments.apiBase` で差し替え、ランナーにサーバー URL とトークンを渡します:

```swift
var config = TestRunnerConfig()
config.mockServerURL = URL(string: "http://localhost:8790")
config.mockToken = ProcessInfo.processInfo.environment["JSONUI_MOCK_TOKEN"]
```

- screen テストの root `mocks`（例: `{"listStocks": "empty"}`）は、ケース実行前に
  シナリオを設定してからアプリを起動して適用されます（ハーネスが先に起動していたとき
  ＝`runnerLaunchesApp` が false のときは起動し直す。シナリオはファイル単位。
  正常/空/エラーは別ファイルに分割）。
- flow テストでは `setMocks` ステップで遷移途中にシナリオを切り替えます（次の遷移で再 fetch）。
- 各実行の終了時にシナリオは `default` にリセットされます。
