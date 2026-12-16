import ServiceManagement

@MainActor
public protocol LaunchAtLoginControlling {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() async throws
}

public struct LaunchAtLogin: LaunchAtLoginControlling {
    public init() {}

    public var status: SMAppService.Status { SMAppService.mainApp.status }
    public func register() throws { try SMAppService.mainApp.register() }
    public func unregister() async throws { try await SMAppService.mainApp.unregister() }
}
