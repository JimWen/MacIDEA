import Foundation
import Testing
@testable import MacIDEA

@Suite("macOS performance baseline definitions")
struct MacIDEAPerformanceBaselineTests {
    @Test
    func keepsTheThreeEditorFixtureSizesStable() {
        #expect(MacIDEAPerformanceFixture.all.map(\.label) == ["10KiB", "500KiB", "2MiB"])
        #expect(MacIDEAPerformanceFixture.all.map(\.byteCount) == [10 * 1024, 500 * 1024, 2 * 1024 * 1024])
    }

    @Test
    func keepsTheScenarioOrderStableForReports() {
        #expect(MacIDEAPerformanceScenario.allCases.map(\.rawValue) == ["T", "N", "D", "S", "Term", "R"])
    }

    @Test
    func configurationMarkerIncludesTheMeasurementIdentity() {
        let marker = MacIDEAPerformanceBaseline.configurationMarker(environment: [
            "MACIDEA_PERFORMANCE_SCENARIO": "T",
            "MACIDEA_PERFORMANCE_FIXTURE_BYTES": "512000"
        ])

        #expect(marker == "MACIDEA_BASELINE_CONFIG scenario=T fixture_bytes=512000 fps_monitor=disabled")
    }
}
