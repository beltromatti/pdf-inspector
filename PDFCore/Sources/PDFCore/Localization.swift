import Foundation

/// Looks up a user-facing string in the package catalog. English is the source language.
func L(_ value: String.LocalizationValue) -> String { String(localized: value, bundle: .module) }
