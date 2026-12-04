import Foundation
import NeoAnkiCore

@main
struct AcademyRubyCommand {
    static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count == 3, args[0] == "--apply" else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSLocalizedDescriptionKey: "Usage: neoanki-academy-ruby --apply PLAN.json LIBRARY.sqlite"
            ])
        }
        let plan = try JSONDecoder().decode(AcademyRubyMigrationPlan.self,
                                            from: Data(contentsOf: URL(fileURLWithPath: args[1])))
        let result = try await plan.apply(to: URL(fileURLWithPath: args[2]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(result), as: UTF8.self))
    }
}
