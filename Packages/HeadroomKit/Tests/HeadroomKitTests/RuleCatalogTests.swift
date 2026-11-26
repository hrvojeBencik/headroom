import Foundation
import Testing
@testable import HeadroomKit

@Suite struct RuleCatalogTests {
    @Test func bundledCatalogIsValid() throws {
        let c = try RuleCatalog.bundled()
        #expect(c.rules.count == 23)
        #expect(c.validationProblems().isEmpty)
    }

    @Test func derivedDataRuleMatchesSpec() throws {
        let r = try #require(try RuleCatalog.bundled().rule(id: "xcode.derived-data"))
        #expect(r.locations == ["~/Library/Developer/Xcode/DerivedData/*"])
        #expect(r.defaultAction == .delete)
        #expect(r.checkedByDefault)
        #expect(r.quitFirst == ["com.apple.dt.Xcode"])
    }

    @Test func uncheckedByDefaultRulesMatchSpec() throws {
        let ids = try RuleCatalog.bundled().rules.filter { !$0.checkedByDefault }.map(\.id).sorted()
        #expect(ids == ["android.avd", "android.system-images", "docker.prune", "general.app-caches", "general.trash", "xcode.archives"])
    }

    @Test func validationCatchesDuplicatesAndBadMethods() throws {
        let json = """
        {"rules": [
          {"id":"a","group":"general","name":"A","summary":"s","rebuiltBy":"r","method":"files",
           "locations":["~/x"],"defaultAction":"delete","checkedByDefault":true},
          {"id":"a","group":"general","name":"A","summary":"s","rebuiltBy":"r","method":"files",
           "locations":["~/y"],"defaultAction":"run","checkedByDefault":true}
        ]}
        """
        let c = try RuleCatalog(data: Data(json.utf8))
        #expect(c.validationProblems().count == 2)
    }

    @Test func validationCatchesMissingCommandsAndBadPaths() throws {
        let json = """
        {"rules": [
          {"id":"c","group":"packages","name":"C","summary":"s","rebuiltBy":"r","method":"command",
           "command":["x"],"defaultAction":"trash","checkedByDefault":true},
          {"id":"f","group":"general","name":"F","summary":"s","rebuiltBy":"r","method":"files",
           "locations":["/abs"],"excludes":["rel"],"defaultAction":"delete","checkedByDefault":true},
          {"id":"g","group":"general","name":"G","summary":"s","rebuiltBy":"r","method":"files",
           "defaultAction":"delete","checkedByDefault":true}
        ]}
        """
        let problems = try RuleCatalog(data: Data(json.utf8)).validationProblems()
        #expect(problems.count == 5)
    }

    @Test func commandRulesHaveBothCommands() throws {
        let c = try RuleCatalog.bundled()
        let r = try #require(c.rule(id: "docker.prune"))
        #expect(r.command == ["docker", "system", "prune", "-f"])
        #expect(r.sizeCommand == ["docker", "system", "df", "--format", "json"])
    }

    @Test func knownAppsCoverQuitFirstIds() throws {
        let c = try RuleCatalog.bundled()
        for id in c.rules.flatMap({ $0.quitFirst ?? [] }) {
            #expect(KnownApps.names[id] != nil)
        }
    }
}
