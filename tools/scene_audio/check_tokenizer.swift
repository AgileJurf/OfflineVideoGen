import Foundation

enum GenerationError: Error { case invalidTensor, invalidPrompt, incompatibleModel(String) }

@main
struct CheckAudioTokenizer {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let tokenizer = try SceneAudioTokenizer(directory: directory)
        struct Fixture: Decodable {
            struct Case: Decodable { let text: String; let ids: [Int32]; let count: Int }
            let cases: [Case]
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: directory.appendingPathComponent("tokenizer-fixtures.json")))
        var failures = 0
        for item in fixture.cases {
            if item.count > 64 {
                do { _ = try tokenizer.encode(item.text); failures += 1 }
                catch GenerationError.incompatibleModel { }
                continue
            }
            let actual = try tokenizer.encode(item.text)
            if actual.ids != Array(item.ids.prefix(64)) || actual.count != item.count {
                print("Mismatch: \(item.text.debugDescription), actual \(actual.ids.prefix(actual.count)), expected \(item.ids.prefix(item.count))")
                failures += 1
            }
        }
        guard failures == 0 else { exit(1) }
        print("Passed \(fixture.cases.count) fast T5 audio cases, including explicit overflow rejection")
    }
}
