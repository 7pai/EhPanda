import AppModels
import AppTools
import ComposableArchitecture
import DownloadClient
import Foundation
import Testing

struct DownloadPageRetryTests: DownloadFeatureTestCase {
    @Test(arguments: [true, false])
    func retryablePageFailureUsesEachReplacementNodeOnce(autoRetry: Bool) async throws {
        let sessionID = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: sessionID)
        defer { removeTemporaryItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SharedSessionStubURLProtocol.self]
        configuration.httpAdditionalHeaders = [SharedSessionStubURLProtocol.headerKey: sessionID]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let resolvedTokens = LockedBox([String?]())
        SharedSessionStubURLProtocol.setHandler(for: sessionID) { request in
            let lastNode = requestBodyJSONObject(from: request)?["nl"] as? String
            resolvedTokens.value.append(lastNode)
            let next = String(resolvedTokens.value.count)
            let data = try JSONSerialization.data(withJSONObject: [
                "i": "https://images.example.invalid/\(next).jpg", "s": next
            ])
            return (try makeResponse(url: #require(request.url), contentType: "application/json"), data)
        }
        defer { SharedSessionStubURLProtocol.removeHandler(for: sessionID) }
        let transfers = LockedBox([String]())
        let downloader = DownloadPageDownloader { request, _, _ in
            transfers.value.append(request.url?.lastPathComponent ?? "")
            throw AppError.networkingFailed
        }
        let manager = DownloadCoordinator(
            storage: DownloadStore(rootURL: root, fileManager: .default),
            urlSession: session, pageDownloader: downloader, libraryClient: .noop
        )
        let gallery = sampleGallery()
        let payload = DownloadRequestPayload(
            gallery: gallery, galleryDetail: sampleGalleryDetail(gid: gallery.gid, title: gallery.title),
            previewURLs: [:], previewConfig: .normal(rows: 4), host: .ehentai, folderName: "Sample", mode: .initial
        )
        let context = DownloadCoordinator.PageDownloadContext(
            payload: payload, options: .init(autoRetryFailedPages: autoRetry),
            source: .mpv(key: "fixture", imageKeys: [1: "page"]), folderURL: root
        )
        await withDependencies {
            $0.dataCache = DataCache(configuration: .init(rootURL: root))
        } operation: {
            await #expect(throws: AppError.networkingFailed) {
                try await manager.downloadPage(index: 1, context: context, preferredRelativePath: nil)
            }
        }
        #expect(resolvedTokens.value == (autoRetry ? [nil, "1", "2"] : [nil]))
        #expect(transfers.value == (autoRetry ? ["1.jpg", "2.jpg", "3.jpg"] : ["1.jpg"]))
    }
}
