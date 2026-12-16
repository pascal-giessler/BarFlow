import Foundation

struct AboutSettingsModel {
    let version: String
    let project = URL(string: "https://github.com/pascal-giessler/BarFlow")!
    let issues = URL(string: "https://github.com/pascal-giessler/BarFlow/issues")!

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        let release = info["CFBundleShortVersionString"] as? String
        let build = info["CFBundleVersion"] as? String
        switch (release, build) {
        case let (release?, build?): version = "Version \(release) (\(build))"
        case let (release?, nil): version = "Version \(release)"
        case let (nil, build?): version = "Build \(build)"
        default: version = "Development build"
        }
    }
}
