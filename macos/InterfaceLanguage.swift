import Foundation

enum InterfaceLanguage: String, CaseIterable {
    case japanese = "ja"
    case english = "en"

    static let setting = "InterfaceLanguage"
    private static let didChange = Notification.Name("com.exaedge.inputmethod.local-ime.interface-language-changed")
    private static let translations = Dictionary(uniqueKeysWithValues: allCases.compactMap { language in
        Bundle.main.url(forResource: language.rawValue, withExtension: "lproj")
            .flatMap(Bundle.init(url:)).map { (language, $0) }
    })

    // Read on the UI thread. Candidate updates use this value without opening settings.plist.
    private(set) static var current = configuredLanguage()

    var choiceTitle: String { self == .japanese ? "日本語" : "English" }

    var appName: String {
        Self.translations[self]?.localizedString(forKey: "CFBundleDisplayName", value: "Sorekana", table: "InfoPlist")
            ?? "Sorekana"
    }

    func text(_ key: String) -> String {
        Self.translations[self]?.localizedString(forKey: key, value: nil, table: nil) ?? key
    }

    private static func configuredLanguage() -> Self {
        let preference = try? LocalConversion.settingsSnapshot()[setting]
        return preference.flatMap(Self.init(rawValue:)) ?? .japanese
    }

    static func observeChanges() {
        reload()
        _ = DistributedNotificationCenter.default().addObserver(forName: didChange, object: nil, queue: .main) { _ in
            reload()
        }
    }

    static func reload() {
        current = configuredLanguage()
    }

    static func didSave(_ language: Self) {
        current = language
        DistributedNotificationCenter.default().postNotificationName(didChange, object: nil, userInfo: nil,
                                                                      deliverImmediately: true)
    }
}
