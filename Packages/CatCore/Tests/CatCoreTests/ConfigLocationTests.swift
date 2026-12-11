import Foundation
import Testing
@testable import CatCore

struct ConfigLocationTests {
    private let home = URL(filePath: "/Users/tester", directoryHint: .isDirectory)

    @Test func defaultsToDotConfig() {
        let location = ConfigLocation.resolve(environment: [:], homeDirectory: home)
        #expect(location.configFile.path == "/Users/tester/.config/catcommander/config.yaml")
    }

    @Test func honorsAbsoluteXdgConfigHome() {
        let location = ConfigLocation.resolve(environment: ["XDG_CONFIG_HOME": "/tmp/xdg"], homeDirectory: home)
        #expect(location.configFile.path == "/tmp/xdg/catcommander/config.yaml")
    }

    @Test func ignoresRelativeXdgConfigHome() {
        let location = ConfigLocation.resolve(environment: ["XDG_CONFIG_HOME": "relative"], homeDirectory: home)
        #expect(location.directory.path == "/Users/tester/.config/catcommander")
    }
}
