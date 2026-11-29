#if os(macOS)
import MacReceiver

// Team Trackpad の Mac の受け手（公開用）。中身は共有の MacReceiver（Control と分け合う）。
// 何台もの iPhone で 1 台の Mac を使える（1 人 1 つの色の印・参加の QR）。画面共有の直接の線は持たない
runReceiver(.team)
#else
print("TeamTrackpadMac は Mac だけで動きます")
#endif
