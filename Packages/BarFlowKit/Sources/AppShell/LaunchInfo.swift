import Foundation
import Security

struct LaunchInfo {
    let version: String
    let build: String
    let path: String
    let team: String?

    static func current() -> Self {
        let bundle = Bundle.main
        return Self(version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                    build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                    path: bundle.bundlePath, team: signingTeam())
    }

    private static func signingTeam() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
