import Foundation
import Testing
@testable import Glance

@MainActor @Test func permissionDoesNotOverwriteToolbarPreference() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let access = ToolbarAccess(defaults: defaults)
  access.refresh(trusted: false)
  #expect(access.state == .needsPermission)
  #expect(access.requested)
  #expect(defaults.object(forKey: "enabled") == nil)
  access.refresh(trusted: true)
  #expect(access.state == .active)
  access.setRequested(false)
  access.refresh(trusted: true)
  #expect(access.state == .paused)
  let restarted = ToolbarAccess(defaults: defaults)
  #expect(!restarted.requested)
  restarted.setRequested(true)
  restarted.refresh(trusted: false)
  #expect(defaults.bool(forKey: "enabled"))
  restarted.refresh(trusted: true)
  #expect(restarted.state == .active)
}
