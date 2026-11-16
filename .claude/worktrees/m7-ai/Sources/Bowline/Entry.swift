import BowlineCore
import Foundation

@main
enum Entry {
    static func main() {
        let env = ProcessInfo.processInfo.environment
        // ssh re-executes this binary as SSH_ASKPASS; answer the prompt and leave before any UI starts.
        if env["BOWLINE_ASKPASS_SOCK"] != nil {
            exit(AskpassClient.main(arguments: CommandLine.arguments, environment: env))
        }
        // Telnet and serial sessions run this binary inside their PTY as a relay.
        if ["--telnet", "--serial"].contains(CommandLine.arguments.dropFirst().first) {
            exit(Bridge.main(Array(CommandLine.arguments.dropFirst())))
        }
        BowlineApp.main()
    }
}
