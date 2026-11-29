import Foundation

/// 表示の言葉（日本語と英語。2026-11-29 Team Trackpad の公開に向けて）。
/// 端末の言語の 1 番目が日本語なら日本語、ほかは英語。文字列の表を持たず、その場に 2 つ並べて書く（Mac の受け手と iPhone で同じ作り）。
public enum Lang {
    public static let isJapanese: Bool = (Locale.preferredLanguages.first ?? "ja").hasPrefix("ja")
}

/// 日本語と英語の 2 つを並べて書き、端末の言語で選ぶ
public func tr(_ ja: String, _ en: String) -> String { Lang.isJapanese ? ja : en }
