import Foundation

@main
struct MulticardCallTests {
    private static func settings(custom: Bool = false) throws -> CallSettings {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let url = folder.appendingPathComponent(custom ? "calls-custom.json" : "calls-standard.json")
        let data = try Data(contentsOf: url)
        guard let settings = CallSettings.decode(data) else { fatalError("Invalid config") }
        return settings
    }

    static func main() throws {
        let request = "SUTSPROD-10001234"
        let call = MulticardCall(terminal: "Y0123456,F0765432", requests: ["INC-1234", request])
        assert(call?.number(.merchant) == "88007007321,9,123456,1234,1")
        assert(call?.number(.coordinator) == "88007007321,9,123456,1234,2")
        let zeros = MulticardCall(terminal: "AB9000012", requests: ["SUTSPROD-10003"])
        assert(zeros?.number(.merchant) == "88007007321,9,000012,0003,1")
        let standard = try settings()
        let custom = try settings(custom: true)
        let ids = "Y0123456,F0765432"
        let current = MulticardCall(terminal: ids, requests: [request], settings: standard)
        assert(current?.number(.merchant) == call?.number(.merchant))
        assert(current?.number(.coordinator) == call?.number(.coordinator))
        let routed = MulticardCall(terminal: ids, requests: [request], type: "install", settings: custom)
        assert(routed?.number(.merchant) == current?.number(.merchant))
        assert(routed?.number(.coordinator) == "88007007321,,9;,12348007657,2")
        let missing = MulticardCall(terminal: "Y0123456", requests: [request], type: "install", settings: custom)
        assert(missing?.number(.coordinator) == nil)
        assert(missing?.number(.merchant) != nil)
        assert(CallSettings.decode(Data("{}".utf8)) == nil)
        for invalid in ["", "Y12345,123456", ",123456", "123-456", "123456X"] {
            assert(MulticardCall(terminal: invalid, requests: [request]) == nil)
        }
        for invalid in ["", "INC-123456", "SUTSPROD-123", "SUTSPROD-1234X"] {
            assert(MulticardCall(terminal: "123456", requests: [invalid]) == nil)
        }
    }
}
