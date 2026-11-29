# Team Trackpad

**iPhone を Mac のトラックパッドとキーボードにするアプリ。** 1 人で使えば、Mac のトラックパッドやキーボードが急に効かなくなった時の予備に。何人かで使えば、大きな画面につないだ 1 台の Mac を、みんなが自分の iPhone から操作できます。

> 状態：1.0。**Mac 用は [Releases](../../releases/latest) から**（Developer ID で署名・Apple の公証済み）。iPhone のアプリは App Store の審査の前です。動作の確認は iPhone SE（第 2 世代）・iPhone 17e と MacBook Air で行っています。
>
> [プライバシーの方針](docs/privacy.md)（集めない・送らない）・[サポート](docs/support.md)

[English below](#english)

## できること

- **予備のトラックパッド・キーボード**：自分の Mac に一度登録しておけば、トラックパッドやキーボードが効かなくなっても、iPhone を開くだけで Bluetooth で直接つながります（Wi-Fi が無くても使えます）。
- **みんなで 1 台の Mac**：Mac のメニューの「みんなで使う」で参加の QR を出し、読んだ人はすぐ入れます（最大 8 人）。画面には 1 人 1 つの色の印と名前が出て、動かすのは各自の印です。クリック・ドラッグ・文字を打った人に、本物のポインタが移ります（操作している人が 1 秒手を止めたら代われます。押している最中は代わりません）。Mac の人は、参加者を 1 人ずつ外したり、「終わる」で全員を外したりできます。登録した iPhone は、そのまま使えます。
- **トラックパッド**：1 本指で動かす・たたいてクリック・2 回たたいてダブルクリック・たたいて置いたまま待ってからドラッグ。2 本指でスクロール（慣性つき）・右クリック・つまんで拡大縮小・回転。3 本指で Mission Control・デスクトップの切り替え（Mac の「トラックパッド」の設定に合わせる）。指先への震えで手応えを返します。
- **キーボード**：iPhone のキーボード、または iPhone につないだ Bluetooth キーボードの入力を Mac へ送ります。
- **なめらかさ**：iPhone で指が動いた時刻を一緒に送り、Mac 側で並べ直して等速で流します。ボタンを押す直前には、遅らせていた動きを全部出してから押すので、押す位置は指の位置と同じです。

## 作り

| 物 | 場所 |
|---|---|
| iPhone のアプリ | `TeamTrackpadApp/`（入口だけ。画面の本体は `ControlKit/Sources/PadUI/TeamRootView.swift` ほか） |
| Mac の受け手（メニューバーに常駐） | `ControlKit/Sources/TeamTrackpadMac/`（中身は `ControlKit/Sources/MacReceiver/`） |
| つなぎ・暗号・指の動きの見分け | `ControlKit/Sources/ControlCore/` |
| iPhone の画面（トラックパッド役・登録・QR） | `ControlKit/Sources/PadUI/` |

`ControlKit` には、Team Trackpad の部品（つなぎ・暗号・指の動きの見分け・iPhone の画面 `PadUI`・Mac の受け手）だけが入っています。

## 安全の作り

- 自分の Mac には、iPhone を 1 台ずつ登録します。Mac の QR には 5 分・1 回だけ使える鍵しか入っていません。読んだ iPhone と Mac の両方に同じ 6 桁の番号が出て、Mac で「登録する」を押した時だけ、その iPhone だけの鍵が渡ります。登録は Mac のメニューから 1 台ずつ取り消せます。
- 参加の QR の鍵は、Mac のメモリにだけ置きます（保存しません）。「終わる」を押すか受け手を閉じると、その鍵は消え、参加した人は全員切れます。参加の鍵で入った人には、登録の鍵を渡しません。
- 通信は暗号化し、鍵は各端末の Keychain に置きます（ソースや記録には書きません）。登録していない端末・終わった参加の鍵からの入力は受けません。
- Mac の受け手が使う許可は、アクセシビリティ（ポインタとキーを動かす）と Bluetooth だけです。
- 弱い所を見つけたら [SECURITY.md](SECURITY.md) の方法で知らせてください。

## 先に知っておくこと（できない事）

- **Mac の受け手を、先に入れて許可しておく必要があります。** トラックパッドもキーボードも効かなくなってから入れることはできません（許可を押す手段が無いため）。
- 受け手はログインした後に動きます。**再起動の直後のログイン画面（FileVault の解除の画面を含む）では使えません。**
- iPhone 単体で Bluetooth のマウス・キーボードとして Mac につなぐことは、iOS の決まりでできません。そのため Mac の受け手が要ります。
- Mac のポインタは 1 つなので、何人かで使っても、同時にクリックできるのは 1 人です。

## 組み立て

- 要る物：Xcode 26 以降（Swift 6.2）・iOS 18 以降の iPhone・macOS 14 以降の Mac。
- iPhone のアプリ：`TeamTrackpadApp/TeamTrackpadApp.xcodeproj` を開き、Signing の Team を自分の物にしてビルド。
- Mac の受け手：`scripts/build_mac_receiver.sh`（`~/Applications/TeamTrackpadMac.app` に置いて署名します）。初回は「システム設定 › プライバシーとセキュリティ › アクセシビリティ」で Team Trackpad を許可します。
- 試験：`cd ControlKit && swift test`

## 部品とライセンス

[LICENSE](LICENSE) と [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) を見てください。

---

<a id="english"></a>
## English

**Team Trackpad turns your iPhone into a trackpad and keyboard for your Mac.** On your own, it is a spare for when your MacBook's trackpad or keyboard suddenly stops working. With a group, everyone can operate one Mac on a big screen from their own iPhone.

Status: 1.0. **Get the Mac app from [Releases](../../releases/latest)** (Developer ID signed and notarized). The iPhone app is awaiting App Store review. [Privacy Policy](docs/privacy.md) (no data collected) · [Support](docs/support.md)

- Spare input: register your Mac once; if its trackpad or keyboard fails, open the app and it connects directly over Bluetooth LE (no Wi-Fi needed).
- One Mac, many people: choose "Use together" in the Mac's menu to show a join QR code; anyone who scans it is in (up to 8 people). Each person gets a colored marker with their name on the screen and moves their own marker. The real pointer goes to whoever clicks, drags or types; it changes hands once the current person has been idle for 1 second, and never while a button is held. The Mac's owner can remove people one by one or end the session for everyone. Registered iPhones are unaffected.
- Trackpad: tap to click, double tap, tap-and-hold-then-drag, two-finger scroll with momentum, secondary click, pinch, rotate, three-finger Mission Control / Spaces (follows your Mac's trackpad settings), haptic feedback.
- Keyboard: sends input from the iPhone keyboard or a Bluetooth keyboard paired to the iPhone.
- Smoothness: motion is timestamped on the iPhone and replayed at an even pace on the Mac; button presses flush pending motion first so clicks land exactly where your finger is.

Layout: `TeamTrackpadApp/` (iPhone app shell), `ControlKit/Sources/TeamTrackpadMac/` + `MacReceiver/` (Mac menu bar receiver), `ControlKit/Sources/ControlCore/` (transport, crypto, gesture engine), `ControlKit/Sources/PadUI/` (iPhone screens: trackpad, registration, QR). `ControlKit` contains only the parts Team Trackpad uses.

Security: your own iPhones are registered one at a time — the Mac's QR code holds only a single-use key valid for 5 minutes, both screens show the same 6-digit code, and the iPhone receives its own per-device key only after you click "Register" on the Mac; devices can be revoked one by one. The join key for group use is kept only in the Mac's memory and is destroyed when the session ends or the receiver quits; guests never receive a registration key. Traffic is encrypted; keys live in the Keychain. The Mac receiver only needs the Accessibility and Bluetooth permissions. See [SECURITY.md](SECURITY.md).

Limitations: the Mac receiver must be installed and granted Accessibility permission **before** your built-in input fails. It runs after login. It cannot operate the login window right after a restart, including the FileVault unlock screen. iOS does not allow an app to act as a standard Bluetooth HID mouse or keyboard, which is why the receiver is required. A Mac has one pointer, so only one person can click at a time.

Build: Xcode 26+ (Swift 6.2). Open `TeamTrackpadApp/TeamTrackpadApp.xcodeproj` for the iPhone app. Run `scripts/build_mac_receiver.sh` for the Mac receiver. Run `cd ControlKit && swift test` for the tests.
