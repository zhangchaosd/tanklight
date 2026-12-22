import Darwin

@main
enum Main {
    static func main() {
        if let tool = CommandLineTool(arguments: Array(CommandLine.arguments.dropFirst())) {
            exit(tool.run())
        }
        if Launch.isHeadless {
            Launch.runHeadless()
        } else {
            TankLightApp.main()
        }
    }
}
