import Testing
@testable import HeadroomKit

// `#expect` cannot call a mutating member directly, so each test calls the policy through a local function.

@Test func alertsOncePerCrossing() {
    var p = LowSpaceAlertPolicy(thresholdGB: 20)
    func alert(_ free: Int64) -> Bool { p.shouldAlert(freeBytes: free) }
    #expect(!alert(25_000_000_000)); #expect(alert(19_000_000_000))
    #expect(!alert(18_000_000_000)); #expect(!alert(24_000_000_000))
    #expect(!alert(19_000_000_000))
    #expect(!alert(25_000_000_001)); #expect(alert(19_000_000_000))
}

@Test func exactlyAtThresholdDoesNotAlert() {
    var p = LowSpaceAlertPolicy(thresholdGB: 20)
    func alert(_ free: Int64) -> Bool { p.shouldAlert(freeBytes: free) }
    #expect(!alert(20_000_000_000))
    #expect(alert(19_999_999_999))
}

@Test func rebuildingForANewThresholdArmsAgain() {
    var p = LowSpaceAlertPolicy(thresholdGB: 20)
    func alert(_ free: Int64) -> Bool { p.shouldAlert(freeBytes: free) }
    #expect(alert(19_000_000_000))
    #expect(!alert(19_000_000_000))
    // The app rebuilds the policy when the setting changes, which arms it again.
    p = LowSpaceAlertPolicy(thresholdGB: 30)
    #expect(alert(19_000_000_000))
    #expect(!alert(19_000_000_000))
}
