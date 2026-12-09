import AppModels
import Foundation

public enum DiagnosticExportScope: Equatable, Sendable {
    public static let defaultRecentRunLimit = 5

    case currentView(selectedRunURL: URL?, currentRunURL: URL?)
    case recentRuns(limit: Int = Self.defaultRecentRunLimit, currentRunURL: URL?)
}

/// Only the environment and the download preferences needed to interpret an exported run.
public struct DiagnosticExportSummary: Equatable, Sendable {
    public let exportDate: Date
    public let appVersion: String
    public let buildNumber: String
    public let systemVersion: String
    public let deviceModel: String
    public let galleryHost: GalleryHost
    public let downloadThreadLimit: Int
    public let downloadAllowCellular: Bool
    public let downloadAutoRetryFailedPages: Bool
    public let bypassSNIFiltering: Bool
    public let verboseDiagnostics: Bool
    public var runFileCount: Int

    public init(
        exportDate: Date,
        appVersion: String,
        buildNumber: String,
        systemVersion: String,
        deviceModel: String,
        galleryHost: GalleryHost,
        downloadThreadLimit: Int,
        downloadAllowCellular: Bool,
        downloadAutoRetryFailedPages: Bool,
        bypassSNIFiltering: Bool,
        verboseDiagnostics: Bool,
        runFileCount: Int
    ) {
        self.exportDate = exportDate
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.systemVersion = systemVersion
        self.deviceModel = deviceModel
        self.galleryHost = galleryHost
        self.downloadThreadLimit = downloadThreadLimit
        self.downloadAllowCellular = downloadAllowCellular
        self.downloadAutoRetryFailedPages = downloadAutoRetryFailedPages
        self.bypassSNIFiltering = bypassSNIFiltering
        self.verboseDiagnostics = verboseDiagnostics
        self.runFileCount = runFileCount
    }

    var formattedHeader: String {
        DiagnosticLogSanitizer.sanitize("""
            [Environment]
            exportDate=\(exportDate.ISO8601Format())
            appVersion=\(appVersion)
            buildNumber=\(buildNumber)
            systemVersion=\(systemVersion)
            deviceModel=\(deviceModel)
            galleryHost=\(galleryHost.rawValue)
            downloadThreadLimit=\(downloadThreadLimit)
            downloadAllowCellular=\(downloadAllowCellular)
            downloadAutoRetryFailedPages=\(downloadAutoRetryFailedPages)
            bypassSNIFiltering=\(bypassSNIFiltering)
            verboseDiagnostics=\(verboseDiagnostics)
            runFileCount=\(runFileCount)
            """)
    }
}
