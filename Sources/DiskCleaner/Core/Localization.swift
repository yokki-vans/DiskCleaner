import Foundation

private enum Localization {
    // A standalone app embeds the SwiftPM resources in Contents/Resources.
    // A command launched by SwiftPM finds the same bundle next to the executable.
    static let bundle = Bundle.main.resourceURL
        .flatMap { Bundle(url: $0.appendingPathComponent("DiskCleaner_DiskCleaner.bundle")) } ?? .module
}

func tr(_ key: String, _ arguments: Any...) -> String {
    let format = Localization.bundle.localizedString(forKey: key, value: key, table: nil)
    guard !arguments.isEmpty else { return format }
    return String(format: format, locale: Locale.current, arguments: arguments.map { String(describing: $0) })
}
