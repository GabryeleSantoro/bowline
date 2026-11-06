import BastionCore
import Foundation

@main
enum Entry {
    static func main() {
        let env = ProcessInfo.processInfo.environment
        // ssh re-executes this binary as SSH_ASKPASS; answer the prompt and leave before any UI starts.
        if env["BASTION_ASKPASS_SOCK"] != nil {
            exit(AskpassClient.main(arguments: CommandLine.arguments, environment: env))
        }
        BastionApp.main()
    }
}
