import Path
import CryptoKit
import Version
import XcodesKit
@testable import Xcodes
import XCTest
import CommonCrypto
import BigNum
import SRP
import os

private final class AppStateUpdateTestLockedBox<Value: Sendable>: Sendable {
    private let storage: OSAllocatedUnfairLock<Value>

    init(_ value: Value) {
        self.storage = OSAllocatedUnfairLock(initialState: value)
    }

    func read<Result: Sendable>(_ body: @Sendable (Value) -> Result) -> Result {
        storage.withLock { body($0) }
    }

    func withValue<Result: Sendable>(_ body: @Sendable (inout Value) -> Result) -> Result {
        storage.withLock { body(&$0) }
    }
}

@MainActor
class AppStateUpdateTests: XCTestCase {
    var subject: AppState!

    override func setUpWithError() throws {
        Current = .mock
        syncXcodesKitMocks()
        subject = AppState()
    }

    func test_ListSearchShowsMatchesDirectlyAndRestoresGroupingWhenCleared() {
        let xcodes = ["27.0.0+27A1", "27.0.0-beta.2+27A2", "27.0.0-beta.1+27A0", "26.5.0+17E1"].map {
            Xcode(version: Version($0)!, installState: .notInstalled, selected: false, icon: nil)
        }
        let entries = xcodes.enumerated().map { XcodeListEntry(index: $0.offset, xcode: $0.element) }
        var snapshot = XcodeListSnapshot(xcodes: entries, allXcodes: xcodes)
        let expansion = XcodeListExpansion(majorVersions: [26], minorVersions: ["26.5"])
        let initialRows = snapshot.rows(expansion: expansion).map(\.id)
        XCTAssertNil(snapshot.flatEntries(grouped: true))

        snapshot.search("  bEtA ")
        for grouped in [true, false] {
            XCTAssertEqual(snapshot.flatEntries(grouped: grouped)?.map(\.xcode.id), [xcodes[1].id, xcodes[2].id])
        }
        snapshot.search("27.0 beta 2")
        XCTAssertEqual(snapshot.flatEntries(grouped: true)?.map(\.xcode.id), [xcodes[1].id])
        snapshot.search("no matches")
        XCTAssertEqual(snapshot.flatEntries(grouped: true)?.count, 0)

        snapshot.search("  ")
        XCTAssertNil(snapshot.flatEntries(grouped: true))
        XCTAssertEqual(snapshot.rows(expansion: expansion).map(\.id), initialRows)
        XCTAssertEqual(snapshot.flatEntries(grouped: false)?.map(\.xcode.id), xcodes.map(\.id))
    }

    func test_ListSearchUsesFilteredEntriesWhenCatalogRefreshes() {
        let release = Xcode(version: Version("27.0.0")!, installState: .notInstalled, selected: false, icon: nil)
        let beta = Xcode(version: Version("27.0.0-beta.2")!, installState: .notInstalled, selected: false, icon: nil)
        let excluded = Xcode(version: Version("26.5.0-beta.1")!, installState: .notInstalled, selected: false, icon: nil)
        let snapshot = XcodeListSnapshot(
            xcodes: [XcodeListEntry(index: 0, xcode: release), XcodeListEntry(index: 1, xcode: beta)],
            allXcodes: [release, beta, excluded],
            searchText: "beta"
        )
        XCTAssertEqual(snapshot.flatEntries(grouped: true)?.map(\.xcode.id), [beta.id])
    }

    func test_GroupedListExpansion_OnlyRemovesDescendantsOfCollapsedMajor() {
        var expansion = XcodeListExpansion(majorVersions: [26, 27], minorVersions: ["26.5", "26.6", "27.0"])
        expansion.toggleMajor(26, minorIDs: ["26.5", "26.6"])
        XCTAssertEqual(expansion.majorVersions, [27])
        XCTAssertEqual(expansion.minorVersions, ["27.0"])
        expansion.toggleMajor(26, minorIDs: ["26.5", "26.6"])
        XCTAssertEqual(expansion.majorVersions, [26, 27])
        XCTAssertEqual(expansion.minorVersions, ["27.0"])
    }

    func test_GroupedListSnapshot_ShowsOnlyExpandedDescendantsWithStableIdentity() {
        let xcodes = ["27.0.0+27A1", "26.6.0+17F1", "26.5.0+17E1"].map {
            Xcode(version: Version($0)!, installState: .notInstalled, selected: false, icon: nil)
        }
        let entries = xcodes.enumerated().map { XcodeListEntry(index: $0.offset, xcode: $0.element) }
        let snapshot = XcodeListSnapshot(xcodes: entries, allXcodes: xcodes)
        var expansion = XcodeListExpansion(majorVersions: [], minorVersions: [])
        XCTAssertEqual(snapshot.rows(expansion: expansion).map(\.id), ["major-27", "major-26"])

        expansion.toggleMajor(26, minorIDs: ["26.6", "26.5"])
        XCTAssertEqual(snapshot.rows(expansion: expansion).map(\.id), ["major-27", "major-26", "minor-26.6", "minor-26.5"])
        expansion.toggleMinor("26.6")
        let expandedRows = snapshot.rows(expansion: expansion)
        XCTAssertEqual(expandedRows.count, 5)
        guard case let .version(entry, _, _, _) = expandedRows[3] else {
            return XCTFail("Expanded minor should immediately contain its version row")
        }
        XCTAssertEqual(entry.xcode.id, xcodes[1].id)
        let versionID = expandedRows[3].id
        let reindexed = xcodes.reversed().enumerated().map { XcodeListEntry(index: $0.offset, xcode: $0.element) }
        let refreshed = XcodeListSnapshot(xcodes: reindexed, allXcodes: xcodes)
        XCTAssertEqual(refreshed.rows(expansion: expansion)[3].id, versionID)
        expansion.toggleMinor("26.6")
        XCTAssertEqual(snapshot.rows(expansion: expansion).count, 4)
    }

    func test_GroupedListSnapshot_PreservesActiveVersionAndLatestReleaseSummary() throws {
        let stable = Xcode(version: Version("27.0.0+27A1")!, installState: .notInstalled, selected: false, icon: nil)
        let activeBeta = Xcode(version: Version("27.0.0-beta.6+27A0")!, installState: .installed(Path("/Applications/Xcode-Beta.app")!), selected: true, icon: nil)
        let xcodes = [stable, activeBeta]
        let snapshot = XcodeListSnapshot(xcodes: xcodes.enumerated().map { XcodeListEntry(index: $0.offset, xcode: $0.element) }, allXcodes: xcodes)
        let summary = try XCTUnwrap(snapshot.majors.first?.summary)
        XCTAssertEqual(summary.latestRelease?.id, stable.id)
        XCTAssertEqual(summary.selectedVersion?.id, activeBeta.id)
        XCTAssertEqual(summary.latestSelectionTarget?.id, activeBeta.id)
        let rows = snapshot.rows(expansion: XcodeListExpansion(majorVersions: [27], minorVersions: ["27.0"]))
        let replacement = rows.compactMap { row -> Xcode? in
            if case let .version(entry, _, _, replacement) = row, entry.xcode.selected { return replacement }
            return nil
        }.first
        XCTAssertEqual(replacement?.id, stable.id)
    }

    func test_AutoDownloadPlatformsSelection_RoundTrips() {
        XCTAssertTrue(AutoDownloadPlatformsSelection(rawValue: "").isEmpty)
        XCTAssertTrue(AutoDownloadPlatformsSelection(rawValue: "all").includes(.visionOS))

        let selection = AutoDownloadPlatformsSelection(platforms: [.watchOS, .iOS])
        XCTAssertEqual(selection.rawValue, "com.apple.platform.iphoneos,com.apple.platform.watchos")
        XCTAssertEqual(AutoDownloadPlatformsSelection(rawValue: selection.rawValue), selection)
        XCTAssertFalse(selection.includes(.tvOS))
    }

    func test_RuntimesToAutoDownload_PicksSelectedPlatformsMatchingSDKsAndArchitecture() throws {
        let runtimes = try [
            runtime(platform: "iphoneos", identifier: "ios-arm", sdkBuild: "24A5422a", simulatorBuild: "24A5422a", architectures: ["arm64"]),
            runtime(platform: "iphoneos", identifier: "ios-universal", sdkBuild: "24A5422a", simulatorBuild: "24A5422a", architectures: ["arm64", "x86_64"]),
            runtime(platform: "iphoneos", identifier: "ios-older", sdkBuild: "24A5408c", simulatorBuild: "24A5408c", architectures: ["arm64"]),
            runtime(platform: "watchos", identifier: "watch-arm", sdkBuild: "24R5355a", simulatorBuild: "24R5355a", architectures: ["arm64"]),
            runtime(platform: "appletvos", identifier: "tv-arm", sdkBuild: "24J5356a", simulatorBuild: "24J5356a", architectures: ["arm64"]),
        ]

        let picked = AppState.runtimesToAutoDownload(
            sdkBuilds: ["24A5422a", "24R5355a", "24J5356a"],
            downloadableRuntimes: runtimes,
            selection: AutoDownloadPlatformsSelection(platforms: [.iOS, .watchOS]),
            variant: .appleSilicon,
            isInstalled: { $0.identifier == "watch-arm" }
        )

        XCTAssertEqual(picked.map(\.identifier), ["ios-arm"])
    }

    func test_RuntimesToAutoDownload_NothingSelectedDownloadsNothing() throws {
        let runtimes = try [runtime(platform: "iphoneos", identifier: "ios-arm", sdkBuild: "24A5422a", simulatorBuild: "24A5422a", architectures: ["arm64"])]

        let picked = AppState.runtimesToAutoDownload(
            sdkBuilds: ["24A5422a"],
            downloadableRuntimes: runtimes,
            selection: AutoDownloadPlatformsSelection(),
            variant: .appleSilicon,
            isInstalled: { _ in false }
        )

        XCTAssertTrue(picked.isEmpty)
    }

    private func runtime(platform: String, identifier: String, sdkBuild: String, simulatorBuild: String, architectures: [String]) throws -> DownloadableRuntime {
        let json: [String: Any] = [
            "sdkBuildUpdate": [sdkBuild],
            "architectures": architectures,
            "name": identifier,
            "platform": "com.apple.platform.\(platform)",
            "simulatorVersion": ["version": "27.0", "buildUpdate": simulatorBuild],
            "contentType": "cryptexDiskImage",
            "dictionaryVersion": 2,
            "version": "27.0.0.1",
            "category": "simulator",
            "identifier": identifier,
            "fileSize": 1,
        ]
        return try JSONDecoder().decode(DownloadableRuntime.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func test_UninstallWithPlatforms_KeepsPlatformsWhenXcodeRemovalFails() async throws {
        let xcode = Xcode(version: Version("27.0.0")!, installState: .installed(Path("/Applications/Xcode-Test.app")!), selected: false, icon: nil)
        subject.allXcodes = [xcode]
        let platform = try runtime(platform: "iphoneos", identifier: "ios-test", sdkBuild: "24A1", simulatorBuild: "24A1", architectures: ["arm64"])
        Current.files.trashItem = { _ in
            throw NSError(domain: "UninstallTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Xcode removal failed"])
        }

        let task = try XCTUnwrap(subject.uninstall(xcode: xcode, removingRuntimes: [platform]))
        await task.value

        // Attempting runtime removal would replace this error with "No simulator found".
        XCTAssertEqual(subject.error?.localizedDescription, "Xcode removal failed")
        XCTAssertEqual(subject.allXcodes.first?.installedPath, xcode.installedPath)
    }

    func test_InstalledRuntimesUsedOnlyByXcode_SkipsSharedAndNotInstalledPlatforms() throws {
        subject.downloadableRuntimes = try [
            platformRuntime(platform: "iphoneos", identifier: "ios-27.0", sdkBuild: "24A430", simulatorBuild: "24A434"),
            platformRuntime(platform: "watchos", identifier: "watch-27.0", sdkBuild: "24R360", simulatorBuild: "24R362"),
            platformRuntime(platform: "appletvos", identifier: "tv-27.0", sdkBuild: "24J360", simulatorBuild: "24J360"),
        ]
        subject.installedRuntimes = [
            CoreSimulatorImage(uuid: "1", path: [:], runtimeInfo: CoreSimulatorRuntimeInfo(build: "24A434", supportedArchitectures: [.arm64])),
            CoreSimulatorImage(uuid: "2", path: [:], runtimeInfo: CoreSimulatorRuntimeInfo(build: "24R362", supportedArchitectures: [.arm64])),
        ]
        let uninstalling = Xcode(
            version: Version("27.0.0+27A266a")!,
            installState: .installed(Path("/Applications/Xcode-27.0.0.app")!),
            selected: false,
            icon: nil,
            sdks: SDKs(iOS: XcodeVersion("24A430"), watchOS: XcodeVersion("24R360"), tvOS: XcodeVersion("24J360")),
            architectures: [.arm64]
        )
        // Another installed Xcode still uses the watchOS runtime
        let other = Xcode(
            version: Version("27.1.0-beta+27A9269")!,
            installState: .installed(Path("/Applications/Xcode-27.1.0-Beta.app")!),
            selected: false,
            icon: nil,
            sdks: SDKs(watchOS: XcodeVersion("24R360")),
            architectures: [.arm64]
        )
        subject.allXcodes = [uninstalling, other]

        // tvOS matches but isn't installed; watchOS is shared
        XCTAssertEqual(subject.installedRuntimesUsedOnly(by: uninstalling).map(\.identifier), ["ios-27.0"])
    }

    func test_LatestInstalledReleaseXcode_SkipsBetasAndNotInstalled() {
        func xcode(_ version: String, installed: Bool) -> Xcode {
            Xcode(
                version: Version(version)!,
                installState: installed ? .installed(Path("/Applications/Xcode-\(version).app")!) : .notInstalled,
                selected: false,
                icon: nil
            )
        }
        subject.allXcodes = [
            xcode("27.2.0-beta.2+27B5028f", installed: true),
            xcode("27.1.0+27B100", installed: false),
            xcode("27.0.0+27A266a", installed: true),
            xcode("26.6.0+17G1", installed: true),
        ]

        XCTAssertEqual(subject.latestInstalledReleaseXcode?.version, Version("27.0.0+27A266a"))
    }

    func test_LatestInstalledReleaseXcode_NilWithOnlyBetas() {
        subject.allXcodes = [
            Xcode(version: Version("27.2.0-beta.2+27B5028f")!, installState: .installed(Path("/Applications/Xcode-Beta.app")!), selected: false, icon: nil)
        ]

        XCTAssertNil(subject.latestInstalledReleaseXcode)
    }

    func test_IsMissingDeveloperToolError() {
        XCTAssertTrue(AppState.isMissingDeveloperToolError(#"xcrun: error: unable to find utility "simctl", not a developer tool or in PATH"#))
        XCTAssertTrue(AppState.isMissingDeveloperToolError("xcode-select: error: tool 'xcodebuild' requires Xcode, but active developer directory '/Library/Developer/CommandLineTools' is a command line tools instance"))
        XCTAssertFalse(AppState.isMissingDeveloperToolError("No simulator found with ios-27.0"))
    }

    private func platformRuntime(platform: String, identifier: String, sdkBuild: String, simulatorBuild: String) throws -> DownloadableRuntime {
        let json: [String: Any] = [
            "sdkBuildUpdate": [sdkBuild],
            "architectures": ["arm64"],
            "name": identifier,
            "platform": "com.apple.platform.\(platform)",
            "simulatorVersion": ["version": "27.0", "buildUpdate": simulatorBuild],
            "contentType": "cryptexDiskImage",
            "dictionaryVersion": 2,
            "version": "27.0.0.1",
            "category": "simulator",
            "identifier": identifier,
            "fileSize": 1,
        ]
        return try JSONDecoder().decode(DownloadableRuntime.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func test_InstalledSDKBuilds_ReadsEachRealSDKOnce() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let xcodeURL = root.appending(path: "Xcode.app")
        func addSDK(platform: String, sdk: String, build: String) throws {
            let coreServices = xcodeURL.appending(path: "Contents/Developer/Platforms/\(platform).platform/Developer/SDKs/\(sdk).sdk/System/Library/CoreServices")
            try FileManager.default.createDirectory(at: coreServices, withIntermediateDirectories: true)
            let plist = try PropertyListSerialization.data(fromPropertyList: ["ProductBuildVersion": build], format: .xml, options: 0)
            try plist.write(to: coreServices.appending(path: "SystemVersion.plist"))
        }
        try addSDK(platform: "iPhoneOS", sdk: "iPhoneOS", build: "24A5422a")
        try addSDK(platform: "iPhoneSimulator", sdk: "iPhoneSimulator", build: "24A5422a")
        try addSDK(platform: "XROS", sdk: "XROS", build: "24M5357a")
        // Versioned SDK names are symlinks to the real SDK and must be skipped
        let sdksURL = xcodeURL.appending(path: "Contents/Developer/Platforms/XROS.platform/Developer/SDKs")
        try FileManager.default.createSymbolicLink(at: sdksURL.appending(path: "XROS27.0.sdk"), withDestinationURL: sdksURL.appending(path: "XROS.sdk"))
        Current.files.contentsAtPath = { FileManager.default.contents(atPath: $0) }

        let builds = InstalledSDKBuilds.builds(forXcodeAt: Path(url: xcodeURL)!, version: Version("27.0.0-beta.6+27A5252f")!)

        XCTAssertEqual(Set(builds), ["24A5422a", "24M5357a"])
        XCTAssertEqual(builds.count, 2)
    }

    func test_PlatformSDKBuilds_PreferInstalledBundleOverReleaseMetadata() {
        let xcode = Xcode(version: Version("27.0.0")!, installState: .notInstalled, selected: false, icon: nil, installedSDKBuilds: ["24A5422a"])
        XCTAssertEqual(xcode.platformSDKBuilds, ["24A5422a"])

        let notInstalled = Xcode(version: Version("27.0.0")!, installState: .notInstalled, selected: false, icon: nil)
        XCTAssertEqual(notInstalled.platformSDKBuilds, [])
    }

    func test_SelectionRefresh_UpdatesActiveBadgeDuringFullRefresh() async throws {
        let firstPath = Path("/Applications/Xcode-26.app")!
        let secondPath = Path("/Applications/Xcode-27.app")!
        Current.files.installedXcodes = { _ in [
            InstalledXcode(path: firstPath, version: Version("26.0.0")!),
            InstalledXcode(path: secondPath, version: Version("27.0.0")!)
        ] }
        await subject.updateInstalledXcodesAsync()
        subject.selectedXcodePath = firstPath.string + "/Contents/Developer"
        XCTAssertTrue(subject.allXcodes.first(where: { $0.installedPath == firstPath })?.selected == true)

        // A catalog refresh must not delay noticing a selection changed outside Xcodes.
        subject.updateTaskIsFullRefresh = true
        let catalogTask = Task<Void, Never> { }
        subject.updateTask = catalogTask
        Current.shell.xcodeSelectPrintPath = { (0, secondPath.string + "/Contents/Developer", "") }

        subject.refreshSelectedXcodePath()
        let task = try XCTUnwrap(subject.selectedXcodeRefreshTask)
        await task.value

        XCTAssertEqual(subject.selectedXcodePath, secondPath.string + "/Contents/Developer")
        XCTAssertTrue(subject.allXcodes.first(where: { $0.installedPath == secondPath })?.selected == true)
        XCTAssertFalse(subject.allXcodes.first(where: { $0.installedPath == firstPath })?.selected == true)
        XCTAssertNotNil(subject.updateTask)
        XCTAssertFalse(catalogTask.isCancelled)
    }

    func test_SelectionRefresh_KeepsSelectionWhenReadFails() async throws {
        let path = "/Applications/Xcode.app/Contents/Developer"
        subject.selectedXcodePath = path
        Current.shell.xcodeSelectPrintPath = { throw HelperClientError.message("Read failed") }

        subject.refreshSelectedXcodePath()
        let task = try XCTUnwrap(subject.selectedXcodeRefreshTask)
        await task.value

        XCTAssertEqual(subject.selectedXcodePath, path)
        XCTAssertNil(subject.error)
        XCTAssertNil(subject.selectedXcodeRefreshTask)
    }

    func test_UpdateIfNeeded_FirstCallThisLaunch_RefreshesEvenWithFreshCache() async throws {
        subject.availableXcodes = [
            AvailableXcode(version: Version("0.0.0")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil)
        ]
        Current.defaults.date = { _ in Date.mock() }
        XCTAssertFalse(subject.isReadyForUpdate)
        let continuations = blockXcodeSelect()

        subject.updateIfNeeded()
        XCTAssertTrue(subject.updateTaskIsFullRefresh)
        XCTAssertTrue(subject.hasRefreshedAvailableXcodesThisLaunch)
        let fullRefreshTaskID = try XCTUnwrap(subject.updateTaskID)

        // Becoming active again must not cancel the running full refresh
        subject.updateIfNeeded()
        XCTAssertEqual(subject.updateTaskID, fullRefreshTaskID)
        XCTAssertTrue(subject.updateTaskIsFullRefresh)

        await cancelUpdateTask(releasing: continuations)
    }

    func test_Update_OnlyRestartsRunningFullRefreshWhenAsked() async throws {
        let continuations = blockXcodeSelect()

        subject.update()
        let firstTask = try XCTUnwrap(subject.updateTask)
        let firstTaskID = try XCTUnwrap(subject.updateTaskID)

        subject.update()
        XCTAssertEqual(subject.updateTaskID, firstTaskID)

        subject.update(restartingInFlightUpdate: true)
        XCTAssertNotNil(subject.updateTaskID)
        XCTAssertNotEqual(subject.updateTaskID, firstTaskID)

        await cancelUpdateTask(releasing: continuations)
        await firstTask.value
    }

    private func blockXcodeSelect() -> AppStateUpdateTestLockedBox<[CheckedContinuation<ProcessOutput, Error>]> {
        let continuations = AppStateUpdateTestLockedBox<[CheckedContinuation<ProcessOutput, Error>]>([])
        Current.shell.xcodeSelectPrintPath = {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                continuations.withValue { $0.append(continuation) }
            }
        }
        return continuations
    }

    private func cancelUpdateTask(releasing continuations: AppStateUpdateTestLockedBox<[CheckedContinuation<ProcessOutput, Error>]>) async {
        let task = subject.updateTask
        task?.cancel()
        for _ in 0..<100 where continuations.read({ $0.isEmpty }) {
            await Task.yield()
        }
        continuations.withValue { pending in
            pending.forEach { $0.resume(throwing: CancellationError()) }
            pending.removeAll()
        }
        await task?.value
    }

    func test_UpdateIfNeeded_OldTaskDoesNotClearReplacementTask() async throws {
        subject.availableXcodes = [
            AvailableXcode(
                version: Version("0.0.0")!,
                url: URL(string: "https://apple.com/xcode.xip")!,
                filename: "mock.xip",
                releaseDate: nil
            )
        ]
        Current.defaults.date = { _ in Date.mock() }
        subject.hasRefreshedAvailableXcodesThisLaunch = true

        let continuations = AppStateUpdateTestLockedBox<[CheckedContinuation<ProcessOutput, Error>]>([])
        Current.shell.xcodeSelectPrintPath = {
            try await withCheckedThrowingContinuation { continuation in
                continuations.withValue { $0.append(continuation) }
            }
        }

        subject.updateIfNeeded()
        for _ in 0..<100 where continuations.read({ $0.count }) < 1 {
            await Task.yield()
        }
        let firstTask = try XCTUnwrap(subject.updateTask)
        XCTAssertEqual(continuations.read { $0.count }, 1)

        subject.updateIfNeeded()
        for _ in 0..<100 where continuations.read({ $0.count }) < 2 {
            await Task.yield()
        }
        let replacementTask = try XCTUnwrap(subject.updateTask)
        XCTAssertEqual(continuations.read { $0.count }, 2)

        continuations.read { $0[0] }.resume(returning: (0, "/Applications/Xcode.app", ""))
        await firstTask.value
        XCTAssertNotNil(subject.updateTask)

        continuations.read { $0[1] }.resume(returning: (0, "/Applications/Xcode-Beta.app", ""))
        await replacementTask.value
        XCTAssertNil(subject.updateTask)
        XCTAssertNil(subject.updateTaskID)
        XCTAssertEqual(subject.selectedXcodePath, "/Applications/Xcode-Beta.app")
    }

    func testDoesNotReplaceInstallState() throws {
        subject.allXcodes = [
            Xcode(version: Version("0.0.0")!, installState: .installing(.unarchiving), selected: false, icon: nil)
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                AvailableXcode(version: Version("0.0.0")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil)
            ],
            installedXcodes: [
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes[0].installState, .installing(.unarchiving))
    }

    func testRemovesUninstalledVersion() throws {
        subject.allXcodes = [
            Xcode(version: Version("0.0.0")!, installState: .installed(Path("/Applications/Xcode-0.0.0.app")!), selected: true, icon: NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil))
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                AvailableXcode(version: Version("0.0.0")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil)
            ],
            installedXcodes: [
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes[0].installState, .notInstalled)
    }

    func testDeterminesIfInstalledByBuildMetadataAlone() throws {
        Current.defaults.string = { key in
            if key == "dataSource" {
                return "apple"
            } else {
                return nil
            }
        }

        subject.allXcodes = [
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                // Note "GM" prerelease identifier
                AvailableXcode(version: Version("0.0.0-GM+ABC123")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil)
            ],
            installedXcodes: [
                InstalledXcode(path: Path("/Applications/Xcode-0.0.0.app")!)!
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes[0].version, Version("0.0.0+ABC123")!)
        XCTAssertEqual(subject.allXcodes[0].installState, .installed(Path("/Applications/Xcode-0.0.0.app")!))
        XCTAssertEqual(subject.allXcodes[0].selected, false)
    }

    func testAdjustedVersionsAreUsedToLookupAvailableXcode() throws {
        Current.defaults.string = { key in
            if key == "dataSource" {
                return "apple"
            } else {
                return nil
            }
        }

        subject.allXcodes = [
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                // Note "GM" prerelease identifier
                AvailableXcode(version: Version("0.0.0-GM+ABC123")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil, sdks: .init(iOS: .init("14.3")))
            ],
            installedXcodes: [
                InstalledXcode(path: Path("/Applications/Xcode-0.0.0.app")!)!
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes[0].version, Version("0.0.0+ABC123")!)
        XCTAssertEqual(subject.allXcodes[0].installState, .installed(Path("/Applications/Xcode-0.0.0.app")!))
        XCTAssertEqual(subject.allXcodes[0].selected, false)
        // XCModel types aren't equatable, so just check for non-nil for now
        XCTAssertNotNil(subject.allXcodes[0].sdks)
    }

    func testAppendingInstalledVersionThatIsNotAvailable() {
        subject.allXcodes = [
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                AvailableXcode(version: Version("1.2.3")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil, sdks: .init(iOS: .init("14.3")))
            ],
            installedXcodes: [
                // There's a version installed which for some reason isn't listed online
                InstalledXcode(path: Path("/Applications/Xcode-0.0.0.app")!)!
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes.map(\.version), [Version("1.2.3")!, Version("0.0.0+ABC123")!])
    }


    func testIdenticalBuilds_KeepsReleaseVersion_WithNeitherInstalled() {
        Current.defaults.string = { key in
            if key == "dataSource" {
                return "xcodeReleases"
            } else {
                return nil
            }
        }

        subject.allXcodes = [
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                AvailableXcode(version: Version("12.4.0+12D4e")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
                AvailableXcode(version: Version("12.4.0-RC+12D4e")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
            ],
            installedXcodes: [
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes.map(\.version), [Version("12.4.0+12D4e")!])
        XCTAssertEqual(subject.allXcodes.map(\.identicalBuilds), [[XcodeID(version: Version("12.4.0+12D4e")!), XcodeID(version: Version("12.4.0-RC+12D4e")!)]])
    }

    func testIdenticalBuilds_DoNotMergeReleaseVersions() {
        Current.defaults.string = { key in
            if key == "dataSource" {
                return "xcodeReleases"
            } else {
                return nil
            }
        }

        subject.allXcodes = [
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                AvailableXcode(version: Version("3.2.3+10M2262")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
                AvailableXcode(version: Version("3.2.3+10M2262")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
            ],
            installedXcodes: [
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes.map(\.version), [Version("3.2.3+10M2262")!, Version("3.2.3+10M2262")!])
        XCTAssertEqual(subject.allXcodes.map(\.identicalBuilds), [[], []])
    }

    func testIdenticalBuilds_KeepsReleaseVersion_WithPrereleaseInstalled() {
        Current.defaults.string = { key in
            if key == "dataSource" {
                return "xcodeReleases"
            } else {
                return nil
            }
        }

        subject.allXcodes = [
        ]

        Current.files.contentsAtPath = { path in
            if path.contains("Info.plist") {
                return """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                    <plist version="1.0">
                    <dict>
                        <key>CFBundleIdentifier</key>
                        <string>com.apple.dt.Xcode</string>
                        <key>CFBundleShortVersionString</key>
                        <string>12.4.0</string>
                    </dict>
                    </plist>
                    """.data(using: .utf8)
            }
            else if path.contains("version.plist") {
                return """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                    <plist version="1.0">
                    <dict>
                        <key>ProductBuildVersion</key>
                        <string>12D4e</string>
                    </dict>
                    </plist>
                    """.data(using: .utf8)
            }
            else {
                return nil
            }
        }

        subject.updateAllXcodes(
            availableXcodes: [
                AvailableXcode(version: Version("12.4.0+12D4e")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
                AvailableXcode(version: Version("12.4.0-RC+12D4e")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
            ],
            installedXcodes: [
                InstalledXcode(path: Path("/Applications/Xcode-12.4.0-RC.app")!)!
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes.map(\.version), [Version("12.4.0+12D4e")!])
        XCTAssertEqual(subject.allXcodes.map(\.identicalBuilds), [[XcodeID(version: Version("12.4.0+12D4e")!), XcodeID(version: Version("12.4.0-RC+12D4e")!)]])
    }

    func testIdenticalBuilds_AppleDataSource_DoNotMergeVersionsWithoutBuildIdentifiers() {
        Current.defaults.string = { key in
            if key == "dataSource" {
                return "apple"
            } else {
                return nil
            }
        }

        subject.allXcodes = [
        ]

        subject.updateAllXcodes(
            availableXcodes: [
                AvailableXcode(version: Version("12.4.0")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
                AvailableXcode(version: Version("12.3.0-RC")!, url: URL(string: "https://apple.com/xcode.xip")!, filename: "mock.xip", releaseDate: nil),
            ],
            installedXcodes: [
            ],
            selectedXcodePath: nil
        )

        XCTAssertEqual(subject.allXcodes.map(\.version), [Version("12.4.0")!, Version("12.3.0-RC")!])
        XCTAssertEqual(subject.allXcodes.map(\.identicalBuilds), [[], []])
    }

    func sha256(data : Data) -> Data {
        var hash = [UInt8](repeating: 0,  count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes {
            _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &hash)
        }
        return Data(hash)
    }

    func testSIRP() throws {
        /*
         Obtaind by running fastlane spaceauth --verbose -u anand.appleseed@example.com with some custom logging

         Starting SIRP Apple ID login
         a: {"a":"VLEKLa+n2cyeYNWbECm45CuS4kCdCxodlTDGlW1FKaUyOrv/RbtN2sM0pVE12zI7k3VkocPC3rN5DZBIkahR6I8JHj/J97dtTvzsR+aNRWTYCT2HGP1PBI0QArp3eitAbFqTWI4+Zw+oOnV8+AYdH/wjbq7gOK4C4dvIHE+FzRwIlmguPb5qu2r47R9W3y1msVdoUGlFBOMOMb7Gyq7F0MaEIFH63lNzGomwq74mfss/cFqurd6fxU+Y7tdVTPZw1GWyBEPiXWpk8sNm2zE+S6zWo5tOsICprU75IC9galh1igfzN7VNe0SUFLNFTbFK+Bb1SFAOrAbBZOmyOG5uSQ==","accountName":"anand.appleseed@example.com","protocols":["s2k","s2k_fo"]}
         Received SIRP signin init response: {"iteration"=>20309, "salt"=>"fIjNflgqSJXACWwwvhDU+w==", "protocol"=>"s2k", "b"=>"PMbU75wwG6rDTySXn2ASWyfQuPoW5ham15SzIscpInwOPE2uk7sePsW4ra0dHcLDUMFQn/LgBggIKOo7YZ9hf1VReiAzXwSKSHdJHjHUURTC2eNpANGUPO1qzuXYgc/MP3MR+GipKHsz+KTLT+8wLjNaiCIHsL/7evJBMw9QqiwhyXlAIm5mGZfhdTVbGpLz2/QzrFmI6pUTrHpio6m1Q74DH3FBxxIeiIcuEdGdeVt9iUweowBRyf2woasTvSV1fbMQbl+lsWPwzt/a73+J30eOGFdSubqSVYh2pV0OLqRz7zPzJars12teCWUV+0WUIaxb14Mp7tlmqcTPuqZe9w==", "c"=>"d-533-eccbc4e9-9564-11ef-84a6-018111c8cc60:PRN"}
         encrypted_password: 40532b4de9353fc537dc62ee84eacebd7ecb5ec26efca98bd01b0380e302100f 32
         bb: 7672345903537871991962715758896796468138571329014139041563495295907370682045347022183702983061785424983278857706335295545994877883818377653653442007828499221881058994644619578239367613808278802931379172730746665773282250642455690715139985911303055104847971308813151718669484181874342088801251592138154023949370621963319928723678385968989085032385411532317797659749008135679504901238396934480214258070495365760319076978872181485178648397361564241555189629889320567561713407566532187413091018319494367244540399242523126294027225387432028960726767445027313453858210115810946641002311734776929442587065438110307439763191
         x: 726436461883978586175291668001486484510457416477927591386889224605776454162
         u: 49415306980415573732801389514223606278850554555635359953422678270536095422201
         private 23161374166158551996079451276150657702422963034121842124445818241826569345033578345120284496449280736328513302994568402583647660370960353252836732307301957364261384324957527103960720408713825427474127658415917826326829664923997096839970397226662116904369925262192683131695683487505523842260218490007066160096482662715246662018133837725691586205535995663334471723776536640973591229093933458552240634178864509015968350855952558520147559154646484379002445961375384929682566525908284011230815908584648931495968206840416022306138033496705677078512266958633477047047323620540878121579549170392075029336954975132431417099801
         S: 4f75b6ea99c2d7d121357cce80c75c8e1bf74a65e8f66f75f8f66a481301afb8bebf0e54a3fac4f8bfdd60c77d6e670c87968b341f62175e25eb1d4f496e4e6596e1a387f2840688a35002419b70115b7902a46544cc7b31eb4c909c0acaeb752835d1562a687c431421510ebc7535c007a2bd12a4f7696c8c96a75a491b1eb9189ade2bef23dd5b0bb962b4f03e7fba7f6ba6fe67ba34cc18647daf3e474876f85dac5a15eb51c99d1ed78783579ffd6c8b6911f72564d87dc8f76519c8fc1535b83743ed5f7d6b8461d7154ce2a874cbb45bf63018352b9b997fbafbd6b15eac2a544a801c0152470796f3b69a84a4a653e5186b30efeeb148ff3c32ab8e08
         K: c5207f707186a52f1adee41bf0a7bc41e51e6dffc25cdaeca8acb7de2710b20a
         hN: 65908899099613711898698321155848703477601840791750658211391687862255842366922
         hG: 23094592799618609623465742609366149076596436609130823198107630312273622653270
         hxor 73599884097654065452785151481733181870375477364472235597514429707329935690908
         response: {"accountName":"anand.appleseed@example.com","c":"d-533-eccbc4e9-9564-11ef-84a6-018111c8cc60:PRN","m1":"f/Bkq8gBTYxl7SyiRd4SXTyE/jM/g6E0mVyZIQDIsPg=","m2":"R2rgqC9cMAtWiXUImOrvs4oF+ccibf8KaFsZQ22WokM=","rememberMe":false}
         */

        let publicKey = Data(base64Encoded:  "VLEKLa+n2cyeYNWbECm45CuS4kCdCxodlTDGlW1FKaUyOrv/RbtN2sM0pVE12zI7k3VkocPC3rN5DZBIkahR6I8JHj/J97dtTvzsR+aNRWTYCT2HGP1PBI0QArp3eitAbFqTWI4+Zw+oOnV8+AYdH/wjbq7gOK4C4dvIHE+FzRwIlmguPb5qu2r47R9W3y1msVdoUGlFBOMOMb7Gyq7F0MaEIFH63lNzGomwq74mfss/cFqurd6fxU+Y7tdVTPZw1GWyBEPiXWpk8sNm2zE+S6zWo5tOsICprU75IC9galh1igfzN7VNe0SUFLNFTbFK+Bb1SFAOrAbBZOmyOG5uSQ==".data(using: .utf8)!)

        let clientKeys = SRPKeyPair(public: .init([UInt8](publicKey!)),
                              private: .init(BigNum("23161374166158551996079451276150657702422963034121842124445818241826569345033578345120284496449280736328513302994568402583647660370960353252836732307301957364261384324957527103960720408713825427474127658415917826326829664923997096839970397226662116904369925262192683131695683487505523842260218490007066160096482662715246662018133837725691586205535995663334471723776536640973591229093933458552240634178864509015968350855952558520147559154646484379002445961375384929682566525908284011230815908584648931495968206840416022306138033496705677078512266958633477047047323620540878121579549170392075029336954975132431417099801")!))

        let password = sha256(data: "example".data(using: .utf8)!)
        let salt = Data(base64Encoded: "fIjNflgqSJXACWwwvhDU+w==".data(using: .utf8)!)!
        let iterations: Int = 20309
        let derivedKeyLength: Int = 32
        var keyArray = Array<UInt8>(repeating: 0, count: derivedKeyLength)

        let result:Int32 = keyArray.withUnsafeMutableBytes { keyBytes -> Int32 in
            let keyBuffer = UnsafeMutablePointer<UInt8>(keyBytes.baseAddress!.assumingMemoryBound(to: UInt8.self))
            return password.withUnsafeBytes { passwordDigestBytes -> Int32 in
                let passwordBuffer = UnsafePointer<UInt8>(passwordDigestBytes.baseAddress!.assumingMemoryBound(to: UInt8.self))
                return salt.withUnsafeBytes { saltBytes -> Int32 in
                    let saltBuffer = UnsafePointer<UInt8>(saltBytes.baseAddress!.assumingMemoryBound(to: UInt8.self))
                    return  CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer,
                        password.count,
                        saltBuffer,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        keyBuffer,
                        derivedKeyLength)

                }
            }
        }

        let expectedKey: [UInt8] = [0x40, 0x53, 0x2b, 0x4d, 0xe9, 0x35, 0x3f, 0xc5, 0x37, 0xdc, 0x62, 0xee, 0x84, 0xea, 0xce, 0xbd, 0x7e, 0xcb, 0x5e, 0xc2, 0x6e, 0xfc, 0xa9, 0x8b, 0xd0, 0x1b, 0x03, 0x80, 0xe3, 0x02, 0x10, 0x0f]

        XCTAssertEqual(expectedKey, keyArray)

        let decodedB = Data(base64Encoded: "PMbU75wwG6rDTySXn2ASWyfQuPoW5ham15SzIscpInwOPE2uk7sePsW4ra0dHcLDUMFQn/LgBggIKOo7YZ9hf1VReiAzXwSKSHdJHjHUURTC2eNpANGUPO1qzuXYgc/MP3MR+GipKHsz+KTLT+8wLjNaiCIHsL/7evJBMw9QqiwhyXlAIm5mGZfhdTVbGpLz2/QzrFmI6pUTrHpio6m1Q74DH3FBxxIeiIcuEdGdeVt9iUweowBRyf2woasTvSV1fbMQbl+lsWPwzt/a73+J30eOGFdSubqSVYh2pV0OLqRz7zPzJars12teCWUV+0WUIaxb14Mp7tlmqcTPuqZe9w==".data(using: .utf8)!)!

        let client = SRPClient(configuration: SRPConfiguration<SHA256>(.N2048))
        let sharedSecret = try client.calculateSharedSecret(password: Data(keyArray), salt: [UInt8](salt), clientKeys: clientKeys, serverPublicKey: .init([UInt8](decodedB)))

        let accountName = "anand.appleseed@example.com"
        let m1 = client.calculateClientProof(username: accountName, salt: [UInt8](salt), clientPublicKey: clientKeys.public, serverPublicKey: .init([UInt8](decodedB)), sharedSecret: .init(sharedSecret.bytes))
        let m2 = client.calculateServerProof(clientPublicKey: clientKeys.public, clientProof: m1, sharedSecret: .init([UInt8](sharedSecret.bytes)))

        XCTAssertEqual(Data(m1).base64EncodedString(), "f/Bkq8gBTYxl7SyiRd4SXTyE/jM/g6E0mVyZIQDIsPg=")
        XCTAssertEqual(Data(m2).base64EncodedString(), "R2rgqC9cMAtWiXUImOrvs4oF+ccibf8KaFsZQ22WokM=")
    }
}
