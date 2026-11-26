import Foundation
import Testing
@testable import HeadroomKit

struct ShellEnvironmentTests {
    @Test func mergedAppendsExtraDirectoriesOnce() {
        let env = ShellEnvironment.merged(loginPath: "/opt/homebrew/bin:/usr/bin", home: URL(filePath: "/h"))
        #expect(env.searchPath == ["/opt/homebrew/bin", "/usr/bin", "/usr/local/go/bin", "/h/.docker/bin", "/h/Library/pnpm", "/usr/local/bin"])
    }

    @Test func mergedUsesFallbackWhenLoginPathMissing() {
        #expect(ShellEnvironment.merged(loginPath: "", home: URL(filePath: "/h")).searchPath.prefix(4) == ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
        #expect(ShellEnvironment.merged(loginPath: nil, home: URL(filePath: "/h")).searchPath.prefix(4) == ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
    }

    @Test func pathVariableJoinsWithColons() {
        let env = ShellEnvironment(searchPath: ["/a", "/b"])
        #expect(env.pathVariable == "/a:/b")
    }

    @Test func resolveFindsExecutableAndRejectsMissing() {
        let env = ShellEnvironment.merged(loginPath: nil, home: URL(filePath: "/h"))
        #expect(env.resolve("sh")?.path == "/usr/bin/sh" || env.resolve("sh")?.path == "/bin/sh")
        #expect(env.resolve("definitely-not-a-tool") == nil)
    }

    @Test func loadReturnsMergedEnvironment() async {
        let env = await ShellEnvironment.load(home: URL(filePath: "/h"))
        #expect(env.searchPath.contains("/usr/bin"))
        #expect(env.searchPath.contains("/usr/local/go/bin"))
    }

    @Test func homeWithSpaceAndAccentIsKeptVerbatim() {
        let env = ShellEnvironment.merged(loginPath: "/usr/bin", home: URL(filePath: "/Users/José Smith"))
        #expect(env.searchPath.contains("/Users/José Smith/.docker/bin"))
        #expect(env.searchPath.contains("/Users/José Smith/Library/pnpm"))
        #expect(env.pathVariable.contains("/Users/José Smith/Library/pnpm"))
    }
}
