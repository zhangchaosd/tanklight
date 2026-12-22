import AppKit

@main
enum Main {
    static func main() {
        if let tool = CommandLineTool(arguments: Array(CommandLine.arguments.dropFirst())) {
            exit(tool.run())
        }
        let models = ProcessInfo.processInfo.environment["TANKLIGHT_SIMULATE"]!
        let radio = SimulatedRadio(models: models, known: Storage.standard.load()?.lamps ?? [])
        let model = try! AppModel(storage: .standard, radio: radio)
        model.start()
        NSApplication.shared.run()
    }
}
