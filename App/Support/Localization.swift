import Foundation

/// Localizes text that travels as a plain `String` before it reaches a view.
func L(_ value: String.LocalizationValue) -> String { String(localized: value) }
