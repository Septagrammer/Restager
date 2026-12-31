import Foundation
import XCTest

/// Execute the production scripts, replacing only external commands. The app
/// directory is always a temporary fixture; no test can install/launch the app.
final class ReleaseScriptsTests: XCTestCase {
    func testBuildUsesReportedSharedOutputAndNeverPackagesLegacyBinaries() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for arch in ["arm64", "x86_64"] {
            try fixture.write("repo/.build/\(arch)-apple-macosx/release/Restager", "stale \(arch)")
        }
        let result = try fixture.run("build.sh")
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertEqual(try fixture.read("repo/dist/Restager.app/Contents/MacOS/Restager"), "new binary")
        let commands = try fixture.commands()
        XCTAssertTrue(commands.contains("swift build -c release --arch arm64 --show-bin-path"))
        XCTAssertTrue(commands.contains("swift build -c release --arch x86_64 --show-bin-path"))
        // Release copies share the bundle ID; none may stay registered or keep a staging duplicate.
        let lines = commands.split(separator: "\n")
        XCTAssertTrue(lines.contains { $0.hasPrefix("lsregister -u ") && $0.hasSuffix("/dmg-staging/Restager.app") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("lsregister -u ") && $0.hasSuffix("/dist/Restager.app") })
        let releases = fixture.root.appendingPathComponent("releases")
        for release in try FileManager.default.contentsOfDirectory(atPath: releases.path) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: releases.appendingPathComponent("\(release)/dmg-staging").path))
        }
    }
    func testBuildFailuresPreserveThePreviousRelease() throws {
        for failure in ["product_path", "actool", "keychain", "sign", "verify_stage", "dmg", "publish", "verify_dist"] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let result = try fixture.run("build.sh", failure: failure)
            XCTAssertNotEqual(result.code, 0, "\(failure): \(result.output)")
            XCTAssertEqual(try fixture.read("repo/dist/previous.txt"), "old release")
            XCTAssertFalse(fixture.exists("repo/.build/restager-build.lock"))
        }
    }

    func testInstallerVerifiesBeforeStoppingAndKeepsOldAppOnPreparationFailure() throws {
        for failure in ["candidate_copy", "candidate_sign", "candidate_verify", "backup_copy"] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let result = try fixture.run("install.sh", failure: failure)
            XCTAssertNotEqual(result.code, 0, "\(failure): \(result.output)")
            XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "old binary")
            XCTAssertFalse(try fixture.commands().contains("kill "), "Preparation must leave the old process alone")
            XCTAssertTrue(fixture.exists("state/running"))
            XCTAssertFalse(fixture.exists("apps/.restager-install.lock"))
        }
    }

    func testInstallerRollsBackSwitchVerificationLaunchAndTCCFailures() throws {
        for failure in ["switch", "installed_verify", "launch", "launch_wait", "tcc"] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let result = try fixture.run("install.sh", failure: failure, adhoc: failure == "tcc")
            XCTAssertNotEqual(result.code, 0, "\(failure): \(result.output)")
            XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "old binary")
            XCTAssertTrue(try fixture.commands().contains("kill -TERM 429001"))
            XCTAssertTrue(fixture.exists("state/running"), "The previous running version must restart after rollback")
            XCTAssertFalse(fixture.exists("apps/.restager-install.lock"))
            XCTAssertTrue(result.output.contains("Recovery files retained"))
        }
    }

    func testSuccessBuildsResourcesVerifiesAllArchitecturesAndRetainsBackups() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let result = try fixture.run("install.sh")
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "new binary")
        let releaseTarget = URL(fileURLWithPath: try fixture.linkTarget("repo/dist")).resolvingSymlinksInPath().path
        let releaseRoot = fixture.root.appendingPathComponent("releases").resolvingSymlinksInPath().path
        XCTAssertTrue(releaseTarget.hasPrefix(releaseRoot + "/"), "Release target \(releaseTarget) must remain inside fixture \(releaseRoot)")
        XCTAssertTrue(fixture.exists("apps/Restager.app/Contents/Resources/Assets.car"))
        let commands = try fixture.commands()
        XCTAssertTrue(commands.contains("xcrun actool"))
        XCTAssertTrue(commands.contains("codesign --verify --strict --all-architectures"))
        for arch in ["arm64", "x86_64"] {
            XCTAssertTrue(commands.split(separator: "\n").contains {
                $0.hasPrefix("lipo ") && $0.hasSuffix("/Contents/MacOS/Restager -verify_arch \(arch)")
            })
        }
        XCTAssertFalse(commands.contains("lipo -verify_arch"), "Native lipo consumes all remaining arguments after -verify_arch as architectures")
        XCTAssertFalse(commands.contains("tccutil "), "Development certificate preserves the grant")
        XCTAssertTrue(result.output.contains("Previous app retained: \(fixture.root.appendingPathComponent("backups").path)"))
        XCTAssertTrue(result.output.contains("Previous release retained:"))
        XCTAssertEqual(try fixture.restagerCopiesInApps(), [], "No duplicate bundle ID may stay under Applications")
        XCTAssertEqual(try fixture.read("\(try XCTUnwrap(fixture.backupDirs().first))/Previous-Restager.app/Contents/MacOS/Restager"), "old binary")
        XCTAssertTrue(commands.split(separator: "\n").contains {
            $0.hasPrefix("lsregister -f ") && $0.hasSuffix("/apps/Restager.app")
        }, "The installed app is re-registered as the only Restager under Applications")
        let lines = commands.split(separator: "\n")
        let verification = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("codesign --verify") && $0.hasSuffix("Candidate-Restager.app") })
        let stop = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("kill ") })
        XCTAssertLessThan(verification, stop)
    }

    func testIdenticalRebuildKeepsTheInstalledBundleAndRunningProcess() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.write("apps/Restager.app/Contents/MacOS/Restager", "new binary")
        let result = try fixture.run("install.sh")
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertTrue(result.output.contains("Already installed, identical code"))
        let commands = try fixture.commands()
        XCTAssertFalse(commands.contains("kill "), "Identical code must not restart Restager")
        XCTAssertFalse(commands.contains("open "))
        XCTAssertFalse(commands.contains("tccutil "))
        XCTAssertTrue(fixture.exists("state/running"))
        XCTAssertEqual(try fixture.restagerCopiesInApps(), [])
        XCTAssertFalse(fixture.exists("apps/.restager-install.lock"))
    }

    func testSuccessMovesLegacyRecoveryCopiesOutOfApplicationsAndPrunesBackups() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        for name in ["AaPEiQ", "Voa0QM"] {
            try fixture.write("apps/.restager-install.\(name)/Previous-Restager.app/Contents/MacOS/Restager", "legacy \(name)")
            try fixture.write("apps/.restager-install.\(name)/Retired-Restager.app/Contents/MacOS/Restager", "legacy \(name)")
        }
        for index in 0..<4 { try fixture.write("backups/install.old\(index)/Previous-Restager.app/marker", "\(index)") }
        let result = try fixture.run("install.sh")
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertEqual(try fixture.restagerCopiesInApps(), [])
        XCTAssertEqual(try fixture.backupDirs().count, 3)
        let commands = try fixture.commands()
        XCTAssertTrue(commands.contains("lsregister -u ") && commands.contains("Retired-Restager.app"))
        XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "new binary")
    }

    func testExistingInstallLockRefusesASecondWriterWithoutBuildingOrStopping() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.directory("apps/.restager-install.lock")
        let result = try fixture.run("install.sh")
        XCTAssertNotEqual(result.code, 0)
        XCTAssertFalse(fixture.exists("state/commands"))
        XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "old binary")
    }

    func testFreshInstallFailureDoesNotLeaveTheFailedReplacementInstalled() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.remove("apps/Restager.app")
        try fixture.remove("state/running")
        let result = try fixture.run("install.sh", failure: "installed_verify")
        XCTAssertNotEqual(result.code, 0, result.output)
        XCTAssertFalse(fixture.exists("apps/Restager.app"))
        XCTAssertFalse(fixture.exists("state/running"))
        XCTAssertFalse(fixture.exists("apps/.restager-install.lock"))
    }

    func testStopFailureLeavesThePreviousBundleAndProcessInPlace() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let result = try fixture.run("install.sh", failure: "stop")
        XCTAssertNotEqual(result.code, 0, result.output)
        XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "old binary")
        XCTAssertTrue(fixture.exists("state/running"))
        XCTAssertTrue(try fixture.commands().contains("kill -TERM 429001"))
        XCTAssertFalse(try fixture.commands().contains("pkill"))
    }

    func testAnotherSameNamedProcessCannotBeStoppedOrCountAsSuccessfulLaunch() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.remove("state/running")
        try fixture.write("state/unrelated", "another Restager")
        let result = try fixture.run("install.sh", failure: "launch_wait")
        XCTAssertNotEqual(result.code, 0, result.output)
        XCTAssertTrue(fixture.exists("state/unrelated"))
        XCTAssertFalse(fixture.exists("state/running"))
        XCTAssertFalse(try fixture.commands().contains("kill -TERM 429002"))
        XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "old binary")
    }

    func testFailedRollbackStopPreservesRunningReplacementAndVerifiedRecoveryCopy() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let result = try fixture.run("install.sh", failure: "rollback_stop")
        XCTAssertNotEqual(result.code, 0, result.output)
        XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "new binary")
        XCTAssertTrue(fixture.exists("state/running"))
        XCTAssertTrue(result.output.contains("replacement could not stop"))
        let backup = try XCTUnwrap(fixture.backupPath())
        XCTAssertEqual(try String(contentsOf: backup.appendingPathComponent("Contents/MacOS/Restager")), "old binary")
    }

    func testAProcessThatExitsBetweenListingAndSignalIsAlreadyStopped() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let result = try fixture.run("install.sh", failure: "vanished_stop")
        XCTAssertEqual(result.code, 0, result.output)
        XCTAssertTrue(fixture.exists("state/running"))
        XCTAssertEqual(try fixture.read("apps/Restager.app/Contents/MacOS/Restager"), "new binary")
        XCTAssertTrue(try fixture.commands().contains("kill -TERM 429001"))
    }

    func testSubsequentReleaseReplacesOnlyTheLinkAndRetainsBothLocalTargets() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        var result = try fixture.run("build.sh")
        XCTAssertEqual(result.code, 0, result.output)
        let firstTarget = try fixture.linkTarget("repo/dist")
        result = try fixture.run("build.sh")
        XCTAssertEqual(result.code, 0, result.output)
        let secondTarget = try fixture.linkTarget("repo/dist")
        XCTAssertNotEqual(firstTarget, secondTarget)
        for path in [firstTarget, secondTarget] {
            XCTAssertEqual(try String(contentsOfFile: path + "/Restager.app/Contents/MacOS/Restager"), "new binary")
        }
    }

    func testSymlinkPublicationFailuresRestoreTheExactPreviousLink() throws {
        for failure in ["publish", "verify_dist"] {
            let fixture = try Fixture()
            defer { fixture.remove() }
            let first = try fixture.run("build.sh")
            XCTAssertEqual(first.code, 0, first.output)
            let previousTarget = try fixture.linkTarget("repo/dist")
            let result = try fixture.run("build.sh", failure: failure)
            XCTAssertNotEqual(result.code, 0)
            XCTAssertEqual(try fixture.linkTarget("repo/dist"), previousTarget)
            XCTAssertEqual(try fixture.read("repo/dist/Restager.app/Contents/MacOS/Restager"), "new binary")
            XCTAssertTrue(result.output.contains("Release files retained:"))
        }
    }

    func testDanglingPriorLinkIsPreservedAndRestoredWithoutTouchingItsTarget() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.remove("repo/dist")
        let missingTarget = fixture.root.appendingPathComponent("missing-release").path
        try fixture.symlink("repo/dist", to: missingTarget)
        let result = try fixture.run("build.sh", failure: "publish")
        XCTAssertNotEqual(result.code, 0)
        XCTAssertEqual(try fixture.linkTarget("repo/dist"), missingTarget)
        XCTAssertFalse(fixture.exists("missing-release"))
    }

    private final class Fixture {
        let root: URL
        private let fm = FileManager.default

        init() throws {
            root = fm.temporaryDirectory.appendingPathComponent("restager-release-tests-\(UUID().uuidString)")
            try directory("repo/scripts")
            try directory("repo/Sources/Restager/Assets.xcassets")
            try directory("bin")
            try directory("state")
            let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            for file in ["build.sh", "install.sh", "scripts/release-common.sh"] {
                try fm.copyItem(at: repository.appendingPathComponent(file), to: root.appendingPathComponent("repo/\(file)"))
            }
            try write("repo/Sources/Restager/Info.plist", "plist")
            try write("repo/Sources/Restager/Icon.icns", "icon")
            try write("repo/dist/previous.txt", "old release")
            try write("apps/Restager.app/Contents/MacOS/Restager", "old binary")
            try write("apps/Restager.app/.signed", "signed")
            try write("state/running", "old")
            try write("bin/mock", Self.mock)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("bin/mock").path)
            for command in ["swift", "lipo", "xcrun", "security", "codesign", "hdiutil", "ditto", "mv", "xattr", "ps", "kill", "open", "sleep", "tccutil", "lsregister"] {
                try fm.createSymbolicLink(atPath: root.appendingPathComponent("bin/\(command)").path, withDestinationPath: "mock")
            }
        }

        func run(_ script: String, failure: String = "", adhoc: Bool = false) throws -> (code: Int32, output: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [root.appendingPathComponent("repo/\(script)").path]
            process.currentDirectoryURL = root.appendingPathComponent("repo")
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = root.appendingPathComponent("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin"
            environment["RESTAGER_APPLICATIONS_DIR"] = root.appendingPathComponent("apps").path
            environment["RESTAGER_RELEASES_DIR"] = root.appendingPathComponent("releases").path
            environment["RESTAGER_BACKUPS_DIR"] = root.appendingPathComponent("backups").path
            environment["RESTAGER_LSREGISTER"] = root.appendingPathComponent("bin/lsregister").path
            environment["FIXTURE_STATE"] = root.appendingPathComponent("state").path
            environment["FAIL_AT"] = failure
            environment["ADHOC"] = adhoc ? "1" : "0"
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        func directory(_ path: String) throws { try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true) }
        func write(_ path: String, _ contents: String) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        func read(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(path).path) }
        func commands() throws -> String { try read("state/commands") }
        func linkTarget(_ path: String) throws -> String { try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent(path).path) }
        func symlink(_ path: String, to destination: String) throws {
            try fm.createSymbolicLink(atPath: root.appendingPathComponent(path).path, withDestinationPath: destination)
        }
        func backupPath() throws -> URL? {
            try fm.contentsOfDirectory(at: root.appendingPathComponent("apps"), includingPropertiesForKeys: nil)
                .first(where: { $0.lastPathComponent.hasPrefix(".restager-install.") })?
                .appendingPathComponent("Previous-Restager.app")
        }
        func remove(_ path: String) throws { try fm.removeItem(at: root.appendingPathComponent(path)) }
        /// Relative paths of Restager bundles under Applications other than the installed one.
        func restagerCopiesInApps() throws -> [String] {
            let apps = root.appendingPathComponent("apps")
            return try fm.contentsOfDirectory(atPath: apps.path).filter { $0.hasPrefix(".restager-install.") && $0 != ".restager-install.lock" }
                .flatMap { dir in try fm.contentsOfDirectory(atPath: apps.appendingPathComponent(dir).path).map { "\(dir)/\($0)" } + [dir] }
        }
        func backupDirs() throws -> [String] {
            guard exists("backups") else { return [] }
            return try fm.contentsOfDirectory(atPath: root.appendingPathComponent("backups").path)
                .filter { $0.hasPrefix("install.") }.map { "backups/\($0)" }
        }
        func remove() { try? fm.removeItem(at: root) }

        private static let mock = #"""
        #!/bin/bash
        set -eu
        tool="${0##*/}"
        printf '%s %s\n' "$tool" "$*" >> "$FIXTURE_STATE/commands"
        case "$tool" in
          swift)
            if [ "$1" = build ]; then
              if [ "${@: -1}" = --show-bin-path ]; then
                [ "$FAIL_AT" != product_path ] || exit 17
                printf '%s\n' "$PWD/.build/new-toolchain/Release"
              else
                arch="${@: -1}"
                mkdir -p .build/new-toolchain/Release
                printf '%s' "$arch" > .build/new-toolchain/Release/Restager
              fi
            fi ;;
          lipo)
            if [ "$1" = -create ]; then
              [ "$(cat "$4")" = arm64 ] && [ "$(cat "$5")" = x86_64 ] || exit 18
              printf 'new binary' > "$3"
            else
              # Native -verify_arch consumes the remaining arguments as arch
              # names. The input file must precede that option, not follow it.
              [ "$#" -eq 3 ] && [ "$2" = -verify_arch ] || exit 18
              { [ "$3" = arm64 ] || [ "$3" = x86_64 ]; } || exit 18
              test -f "$1"
            fi ;;
          xcrun)
            [ "$FAIL_AT" != actool ] || exit 17
            while [ "$1" != --compile ]; do shift; done
            printf assets > "$2/Assets.car" ;;
          security)
            [ "$FAIL_AT" != keychain ] || exit 17
            if [ "$ADHOC" != 1 ]; then printf '%s\n' 'Apple Development'; fi ;;
          codesign)
            app="${@: -1}"
            if [ "$1" = -dvvv ]; then
              test -f "$app/.signed" || exit 1
              printf 'CDHash=%s\n' "$(cksum < "$app/Contents/MacOS/Restager" | cut -d' ' -f1)" >&2
            elif [ "$1" = --force ]; then
              [ "$FAIL_AT" != sign ] || exit 17
              case "$app" in */Candidate-Restager.app) [ "$FAIL_AT" != candidate_sign ] || exit 17;; esac
              printf signed > "$app/.signed"
            else
              [[ "$*" == *--all-architectures* ]] || exit 18
              case "$app" in
                */releases/release.*/dist/Restager.app) [ "$FAIL_AT" != verify_stage ] || exit 17;;
                */repo/dist/Restager.app) [ "$FAIL_AT" != verify_dist ] || exit 17;;
                */Candidate-Restager.app) [ "$FAIL_AT" != candidate_verify ] || exit 17;;
                */apps/Restager.app)
                  if [ "$FAIL_AT" = installed_verify ] && [ "$(cat "$app/Contents/MacOS/Restager")" = 'new binary' ]; then exit 17; fi;;
              esac
              test -f "$app/.signed"
            fi ;;
          hdiutil)
            [ "$FAIL_AT" != dmg ] || exit 17
            if [ "$1" = create ]; then printf dmg > "${@: -1}"; else test -f "${@: -1}"; fi ;;
          ditto)
            case "$2" in
              */Candidate-Restager.app) [ "$FAIL_AT" != candidate_copy ] || exit 17;;
              */Previous-Restager.app) [ "$FAIL_AT" != backup_copy ] || exit 17;;
            esac
            exec /usr/bin/ditto "$@" ;;
          mv)
            case "$1" in
              */Candidate-dist) [ "$FAIL_AT" != publish ] || exit 17;;
              */Candidate-Restager.app) [ "$FAIL_AT" != switch ] || exit 17;;
            esac
            exec /bin/mv "$@" ;;
          ps)
            if [ -f "$FIXTURE_STATE/running" ]; then
              printf '429001 %s/Restager.app/Contents/MacOS/Restager\n' "$(cd "$RESTAGER_APPLICATIONS_DIR" && pwd -P)"
            fi
            if [ -f "$FIXTURE_STATE/unrelated" ]; then printf '429002 /tmp/Other/Restager.app/Contents/MacOS/Restager\n'; fi ;;
          kill)
            [ "$FAIL_AT" != stop ] || exit 17
            if [ "$FAIL_AT" = vanished_stop ]; then rm -f "$FIXTURE_STATE/running"; exit 17; fi
            if [ "$FAIL_AT" = rollback_stop ] && [ -f "$FIXTURE_STATE/launch-failed" ]; then exit 17; fi
            case "${@: -1}" in
              429001) rm -f "$FIXTURE_STATE/running";;
              429002) rm -f "$FIXTURE_STATE/unrelated";;
              *) exit 99;;
            esac ;;
          open)
            if [ "$FAIL_AT" = rollback_stop ]; then
              touch "$FIXTURE_STATE/running" "$FIXTURE_STATE/launch-failed"
              exit 17
            fi
            if [ "$FAIL_AT" = launch_wait ] && [ ! -f "$FIXTURE_STATE/launch-failed" ]; then
              touch "$FIXTURE_STATE/launch-failed"
              exit 0
            fi
            if [ "$FAIL_AT" = launch ] && [ ! -f "$FIXTURE_STATE/launch-failed" ]; then
              touch "$FIXTURE_STATE/launch-failed"
              exit 17
            fi
            printf running > "$FIXTURE_STATE/running" ;;
          tccutil) [ "$FAIL_AT" != tcc ] || exit 17 ;;
          xattr|sleep|lsregister) : ;;
          *) exit 99 ;;
        esac
        """#
    }
}
