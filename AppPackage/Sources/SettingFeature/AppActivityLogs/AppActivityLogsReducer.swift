import AppComponents
import ApplicationClient
import AppModels
import ComposableArchitecture
import Foundation
import LogsClient
import OSLogExt
import Sharing
import UIKit

private let logger = Logger(category: .init(describing: AppActivityLogsReducer.self))

@Reducer
public struct AppActivityLogsReducer: Sendable {
    public enum ExportMode: Equatable, Sendable {
        case currentView, recentRuns
    }

    @ObservableState
    public struct State: Equatable, Sendable {
        // Live, read-only view of the current run + its logs, published by the always-alive
        // `AppActivityLogsPumpReducer`. Read-only so the screen can never write stale data back.
        @SharedReader(.appActivityLogsCurrentRun) public var currentRun: RunLogFile?
        @SharedReader(.appActivityLogsCurrentRunLogs) public var currentRunLogs: [AppActivityLog]
        @Shared(.setting) public var setting: Setting
        @Presents public var toast: AppAlertState<Never>?

        // File-backed log files for previous runs (excludes the current run).
        public var previousRuns = [RunLogFile]()
        // File-backed logs for the currently selected previous run.
        public var selectedRunLogs = [AppActivityLog]()

        // `nil` selects the current run (live/shared); otherwise a previous run's file URL.
        public var selectedRun: URL?
        public var keyword = ""
        public var loadingState: LoadingState = .idle
        public var isExporting = false
        public var exportedFileURL: URL?

        // Derived live from the shared current-run buffer (or the selected previous run), newest
        // first. Computed rather than stored so it tracks the pump's shared writes without an action.
        public var displayedLogs: [AppActivityLog] {
            let source = selectedRun == nil ? currentRunLogs : selectedRunLogs
            let filtered = keyword.isEmpty ? source : source.filter { log in
                [log.dateDescription, String(localized: log.level.title), log.category, log.message]
                    .joined(separator: " ")
                    .caseInsensitiveContains(keyword)
            }
            return filtered.sorted(by: { $0.date > $1.date })
        }

        public init() {}
    }

    public enum Action: Equatable, Sendable {
        case refreshAvailableRuns
        case availableRunsResponse([RunLogFile])
        case selectRun(URL?)
        case runFileResponse([AppActivityLog])
        case queryLogs(String)
        case navigateToFileApp
        case setVerboseDiagnosticLogs(Bool)
        case exportLogs(ExportMode)
        case exportLogsDone(Result<URL, AppError>)
        case dismissExportSheet
        case toast(PresentationAction<Never>)
    }

    @Dependency(\.logsClient) private var logsClient
    @Dependency(\.applicationClient) private var applicationClient
    @Dependency(\.date) private var date

    public init() {}

    public var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .refreshAvailableRuns:
                return .run { send in
                    await send(.availableRunsResponse(await logsClient.listRunFiles()))
                }

            case .availableRunsResponse(let runs):
                // Exclude the current run by file (its count can repeat on earlier days).
                state.previousRuns = runs.filter({ $0.url != state.currentRun?.url })
                return .none

            case .selectRun(let url):
                guard let url, state.previousRuns.contains(where: { $0.url == url }) else {
                    state.selectedRun = nil
                    state.selectedRunLogs = []
                    return .none
                }
                state.selectedRun = url
                state.loadingState = .loading
                return .run { send in
                    let logs: [AppActivityLog]
                    do {
                        logs = try await logsClient.readRunFile(url)
                    } catch {
                        // An unreadable historical run intentionally displays as an empty log file.
                        logs = []
                    }
                    await send(.runFileResponse(logs))
                }

            case .runFileResponse(let logs):
                state.loadingState = .idle
                state.selectedRunLogs = logs
                return .none

            case .queryLogs(let keyword):
                state.keyword = keyword
                return .none

            case .navigateToFileApp:
                return .run { _ in await applicationClient.openFileApp() }

            case .setVerboseDiagnosticLogs(let enabled):
                guard state.setting.isVerboseDiagnosticLogsEnabled != enabled else { return .none }
                state.$setting.withLock({ $0.isVerboseDiagnosticLogsEnabled = enabled })
                logger.notice("VerboseDiagnostics \(enabled, privacy: .public)")
                return .none

            case .exportLogs(let mode):
                guard !state.isExporting, state.exportedFileURL == nil else { return .none }
                state.isExporting = true
                state.toast = nil
                return exportLogs(mode, state: state)

            case .exportLogsDone(let result):
                state.isExporting = false
                switch result {
                case .success(let url):
                    state.exportedFileURL = url
                case .failure:
                    state.toast = .error(caption: .appActivityLogsViewExportFailed)
                }
                return .none

            case .dismissExportSheet:
                state.exportedFileURL = nil
                return .none

            case .toast:
                return .none
            }
        }
        .ifLet(\.$toast, action: \.toast)
    }

    private func exportLogs(_ mode: ExportMode, state: State) -> Effect<Action> {
        let currentURL = state.currentRun?.url
        let scope: DiagnosticExportScope = switch mode {
        case .currentView: .currentView(selectedRunURL: state.selectedRun, currentRunURL: currentURL)
        case .recentRuns: .recentRuns(currentRunURL: currentURL)
        }
        let runFileCount = state.previousRuns.count + (currentURL == nil ? 0 : 1)
        return .run { [setting = state.setting, now = date.now] send in
            let deviceModel = await MainActor.run { UIDevice.current.model }
            let summary = DiagnosticExportSummary(
                exportDate: now,
                appVersion: AppInfo.version,
                buildNumber: AppInfo.build,
                systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                deviceModel: deviceModel,
                galleryHost: setting.galleryHost,
                downloadThreadLimit: setting.downloadThreadLimit,
                downloadAllowCellular: setting.downloadAllowCellular,
                downloadAutoRetryFailedPages: setting.downloadAutoRetryFailedPages,
                bypassSNIFiltering: setting.bypassSNIFiltering,
                verboseDiagnostics: setting.isVerboseDiagnosticLogsEnabled,
                runFileCount: runFileCount
            )
            do {
                let start = ContinuousClock.now
                let url = try await logsClient.exportDiagnosticLogs(scope, summary)
                if setting.isVerboseDiagnosticLogsEnabled {
                    let elapsed = start.duration(to: .now).description
                    logger.notice("""
                        Diagnostic log export succeeded. Scope \(String(describing: mode), privacy: .public), \
                        elapsed \(elapsed, privacy: .public).
                        """)
                }
                await send(.exportLogsDone(.success(url)))
            } catch {
                let code = (error as NSError).code
                logger.error("Diagnostic log export failed (code \(code, privacy: .public))")
                await send(.exportLogsDone(.failure(error as? AppError ?? .fileOperationFailed(""))))
            }
        }
    }
}
