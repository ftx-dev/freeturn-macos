import Testing
@testable import FreeTurnKit

@Test func coreVersionPinned() {
    #expect(AppInfo.coreVersion == "3.12-5.1.0")
}
