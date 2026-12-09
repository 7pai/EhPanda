import AppModels
import Foundation
import Testing

@Suite
struct SettingVerboseDiagnosticsTests {
    @Test
    func missingKeyPreservesExistingPreferencesAndDefaultsToOff() throws {
        var original = Setting(galleryHost: .exhentai, prefetchLimit: 42, bypassSNIFiltering: true)
        original.downloadAllowCellular = false
        original.isSharingAnalyticsData = false
        let data = try JSONEncoder().encode(original)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["enableVerboseDiagnosticLogs"] == nil)

        let decoded = try JSONDecoder().decode(Setting.self, from: data)
        #expect(decoded == original)
        #expect(decoded.enableVerboseDiagnosticLogs == nil)
        #expect(!decoded.isVerboseDiagnosticLogsEnabled)
    }

    @Test(arguments: [true, false])
    func explicitChoiceSurvivesReload(enabled: Bool) throws {
        var setting = Setting()
        setting.isVerboseDiagnosticLogsEnabled = enabled
        let data = try JSONEncoder().encode(setting)
        let decoded = try JSONDecoder().decode(Setting.self, from: data)
        #expect(decoded.enableVerboseDiagnosticLogs == enabled)
        #expect(decoded.isVerboseDiagnosticLogsEnabled == enabled)
    }
}
