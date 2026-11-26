import Foundation
import SunDeckCLICore

private func printUsage() {
    let usage = """
    sundeck-cli v\(EnvParser.cliVersion)
    Usage:
      sundeck-cli session start [--scale <mode>] [--width <px>] [--height <px>] [--fps <n>] [--hdr <true|false>] [--app-name <name>] [--socket <path>] [--strict]
      sundeck-cli session stop [--reason <reason>] [--socket <path>] [--strict]
      sundeck-cli status [--socket <path>] [--strict]
    """
    print(usage)
}

private func runCLI() -> Int32 {
    let args = CommandLine.arguments
    let strictRequested = args.contains("--strict")

    let invocation: ParsedCLIInvocation
    do {
        invocation = try EnvParser.parse(arguments: args)
    } catch let parseError as CLIParseError {
        CLILogger.log(
            level: "warn",
            event: "cli.parse_error",
            message: parseError.localizedDescription,
            fields: ["code": parseError.errorCode, "strict": String(strictRequested)]
        )
        fputs("sundeck-cli: \(parseError.localizedDescription)\n", stderr)
        return strictRequested ? 2 : 0
    } catch {
        CLILogger.log(
            level: "warn",
            event: "cli.parse_error",
            message: error.localizedDescription,
            fields: ["strict": String(strictRequested)]
        )
        fputs("sundeck-cli: \(error.localizedDescription)\n", stderr)
        return strictRequested ? 2 : 0
    }

    switch invocation.command {
    case .help:
        printUsage()
        return 0
    case .version:
        print("sundeck-cli \(EnvParser.cliVersion)")
        return 0
    case .sessionStart, .sessionStop, .status:
        break
    }

    do {
        let result = try IPCClient.send(
            command: invocation.command,
            socketPath: invocation.socketPath,
            timeoutMs: invocation.timeoutMs
        )
        print(result.rawJSONLine)
        if result.ok {
            CLILogger.log(
                level: "info",
                event: "cli.ipc_ok",
                message: "IPC command succeeded.",
                fields: ["socket_path": invocation.socketPath]
            )
            return 0
        } else {
            CLILogger.log(
                level: "warn",
                event: "cli.ipc_business_error",
                message: "Companion returned ok=false.",
                fields: ["socket_path": invocation.socketPath, "strict": String(invocation.strict)]
            )
            return invocation.strict ? 1 : 0
        }
    } catch let ipcError as IPCClientError {
        CLILogger.log(
            level: "warn",
            event: "cli.ipc_transport_error",
            message: ipcError.localizedDescription,
            fields: ["socket_path": invocation.socketPath, "strict": String(invocation.strict)]
        )
        fputs("sundeck-cli: \(ipcError.localizedDescription) (fail-open=\(!invocation.strict))\n", stderr)
        return invocation.strict ? ipcError.strictExitCode : 0
    } catch {
        CLILogger.log(
            level: "warn",
            event: "cli.unexpected_error",
            message: error.localizedDescription,
            fields: ["strict": String(invocation.strict)]
        )
        fputs("sundeck-cli: \(error.localizedDescription)\n", stderr)
        return invocation.strict ? 1 : 0
    }
}

exit(runCLI())
