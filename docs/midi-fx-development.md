# Merlai MIDI FX開発

## 状態とスレッドの境界

「続きを生成」では、原案に加える長さを2〜16小節から選べます。小節数は取り込み時の拍子で換算し、書き出す候補には原案に相当する範囲も含まれます。旧プロジェクトの既定値は「原案と同じ長さを追加」です。

[ADR 0008](adr/0008-arrangement-parts.md) に従い、Generatorの出力は常に入力MIDIを通過させます。取り込んだ原案はベース・コードなどの生成で再利用されます。候補は比較画面からも直接Logicへドラッグでき、試聴や採用にMerlai内の確定操作は不要です。

原案を取り込んだ後、同じサイクル区間を取り込んだ別トラックを入力元メニューで選び、役割を指定して「入力を文脈に追加」を押します。追加できる入力は4件までです。MIDIは原案の拍位置を基準に整列し、重なる範囲を使います。追加入力は読み込み時点のスナップショットです。更新したい場合は同じ入力を再追加します。モデルには役割別の文脈が渡り、内蔵生成はコード・ベース・参照を和声の手がかりとして使います。

MIDIの収集はAudio UnitのProcessorがレンダースレッド上で行い、Cocoa UIは`CaptureProgress`を定期取得して表示と完了フレーズの受け取りを行います。テキスト欄のフォーカスやIME変換は、Processorの収集だけでなくUIの進捗取得・完了処理も止めてはいけません。

入力元一覧の再構築など、テキスト入力に不要なUI更新は編集中だけ延期できます。取り込み状態、解析状態、完了フレーズの取得は常に継続します。UIポーリングから文字列、選択範囲、marked text、first responderを変更しません。

Generatorの状態は`Idle → Armed → Capturing → Ready`または`Failed`です。Audio Analyzerも同じ状態を使います。`Ready`を受け取ったUIはフレーズを一度だけ読み、Generatorでは原案として表示・共有し、Analyzerでは解析入力として公開します。

## ビルドと自動テスト

Apple Silicon Macで実行します。初回は固定コミットのAudioUnitSDKを`target/AudioUnitSDK`へ取得します。

```sh
scripts/build-midi-fx.sh
```

このスクリプトはRust編集ライブラリとModelBridgeをビルドし、MIDIファイル、Generator UI、Analyzer UIのテストを実行してから`dist/MerlaiFX.component`を署名します。UIテストでは通常入力、IME未確定入力、タブ移動、プレースホルダー、取り込み中の入力、ドラッグ書き出しを扱います。

## Logicへの配置と実機確認

```sh
mkdir -p ~/Library/Audio/Plug-Ins/Components
ditto dist/MerlaiFX.component ~/Library/Audio/Plug-Ins/Components/MerlaiFX.component
codesign --verify --strict ~/Library/Audio/Plug-Ins/Components/MerlaiFX.component
auval -v aumi MrFx Mrla
```

Logicが起動中にcomponentを置き換えても、ロード済みバイナリは更新されません。プロジェクトを保存してLogicを完全終了し、再起動してから確認します。

Logic向け変更をPRまで対応する場合は、上記の配置、署名検証、`auval`までをPR作成前の完了条件とします。Logicが起動中でも自動終了はせず、インストール後に再起動が必要なことを報告します。

実機では2小節以上のサイクルを取り込みながら日本語IMEで指示を入力し、次を確認します。

- キャレットと未確定文字が安定し、プレースホルダーが二重描画されない。
- 進捗バーと音数が入力中も更新される。
- フォーカスを外さなくても取り込み完了になり、青い原案が表示される。
- 入力した指示が保持され、完了後に候補生成へ進める。
- Analyzerでは共有名の編集中もオンセット数が進み、完了後に入力元として公開される。

PRには対象トラック、サイクル範囲、入力中に使ったIME、取り込み完了、ピアノロール表示、`auval`の結果を記録します。制作中の曲や市販プリセットはコミットせず、再配布可能な自作MIDIだけを回帰テストに使います。

## 表示状態とポーリング

Generator（250ms）とAnalyzer（120ms）は`MerlaiPollingView`でタイマーを管理します。
Window未接続、ビューまたは祖先の非表示、Windowの非表示・最小化・遮蔽、アプリの非表示では、表示更新を停止します。再表示時は即時に状態を取得し、通常周期へ戻ります。

取り込み開始から完了までだけは非表示でも状態取得を継続します。Readyのフレーズを一度だけ共有し、表示更新は再表示時へ延期します。Failedまたはプロパティ取得失敗では監視を終了します。音声スレッドの取り込み自体は変更していません。Editorが破棄された場合には監視も終了し、後から表示されたEditorが結果を読みます。

AI生成は非表示でも継続しますが、経過時間のタイマーは停止します。再表示で元の開始時刻から経過時間を表示します。

UIホストテストではWindowServerの状態に依存しないよう、ホストWindowの可視状態だけを注入します。実際のタイマーとRunLoopを使い、祖先ビューの非表示、Window切り離し、完了共有のrevision、再表示、失敗、Editor破棄、複数Editor、生成中の表示切替を確認します。Logic固有の遮蔽通知やWindow寿命は実機確認が必要です。

## 操作時間のローカル診断

既定では無効です。プラグインをロードするプロセスの環境変数に`MERLAI_UI_DIAGNOSTICS=1`を設定してから起動すると、Unified Logのsubsystem `com.merlai.midifx`、category `ui-performance`へ30件ごとのp50/p95（ms）を記録します。会話、入力文字、MIDI、プロジェクト名は記録しません。数値はプロセス内のEditorで共有されるため、比較時は測定対象のEditorだけを操作してください。

```sh
MERLAI_UI_DIAGNOSTICS=1 target/merlai-ui-host-test
/usr/bin/log show --last 2m --info --predicate 'subsystem == "com.merlai.midifx" AND category == "ui-performance"'
```

- `generator.poll` / `analyzer.poll`: 状態取得と、その回に必要だった更新処理。
- `focus.handler`: 指示欄へのフォーカス処理。
- `key.handler` / `click.handler`: 指示欄のキー処理／Generatorのボタン・タブのアクション処理。
- `key.dispatch` / `click.dispatch`: OSイベント時刻からローカルイベントモニターまで。
- `key.presentation` / `click.presentation`: OSイベント時刻から、イベント処理後のdefault RunLoopで表示更新をflushするまで。クリックの長押し時間も含みます。画面への物理的な表示完了やAI生成完了の時間ではありません。

診断時のみイベントモニターと表示flushが加わるため、比較の両側で同じ設定を使います。Logicの別プロセスAUホストにはLogic自身の環境がそのまま届くとは限りません。ホストの起動環境に設定し、ログが実際に出ることを確認してください。動作中のLogicや共有AUホストを自動終了しないでください。

実機比較は、変更前に同じ診断コードだけを追加したビルドと変更後のビルドで行います。空のLogicプロジェクトと重いAUを含むプロジェクトの各々で、同じ操作を30回以上繰り返し、入力・フォーカス・タブクリックを別々に測ります。CPU負荷、表示中／非表示、サイクル範囲、IME状態も記録します。非表示中の取り込み完了を別Generatorから読み込み、再表示後の進捗と原案も確認します。計測値が改善しなければそのまま記録し、不要な定期処理の削減と体感遅延の原因を区別してください。

この変更の自動テストは実機p95の改善を保証しません。インストールとLogic実機A/B比較は別工程です。

## Codexモデル選択

提供元でCodexを選ぶと、app-serverの`model/list`から取得したモデルを選択できます。推論の強さはモデルが対応する値だけを表示します。「Codexの既定」および「推論: 既定」はCLIの設定に委ねます。選択はEditor内で保持し、再検出時も有効な値を維持します。Editorを作り直すと既定へ戻ります。

一覧取得に失敗した場合は理由を表示し、「再検出」で再試行できます。既定モデルでの生成は残します。一覧・利用枠のRPCはバックグラウンドで実行し、無応答は10秒で中断して子プロセスを終了します。一覧は最大10ページまで処理します。モデルIDや推論強度は既存の生成リクエストに渡し、推論強度は省略可能なので旧リクエストも利用できます。
