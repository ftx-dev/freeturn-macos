import Testing
@testable import FreeTurnKit

@Test func coreVersionPinned() {
    #expect(AppInfo.coreVersion == "v5.0.0")
}
