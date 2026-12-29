import Foundation

private let prefersTurkish = Locale.preferredLanguages.first?.hasPrefix("tr") ?? false

/// Returns the Turkish or English text, depending on the system language.
func t(_ tr: String, _ en: String) -> String { prefersTurkish ? tr : en }

func formatBytes(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}
