import Foundation

let argv = Array(CommandLine.arguments.dropFirst())

guard let command = argv.first, !["-h", "--help", "help"].contains(command) else {
    print(usageText)
    exit(argv.isEmpty ? 2 : 0)
}

do {
    let options = try parseOptions(Array(argv.dropFirst()))
    switch command {
    case "enroll":
        try await enroll(options)
        exit(0)
    case "verify":
        let matched = try await verify(options)
        print(matched ? "match" : "no match")
        exit(matched ? 0 : 1)
    case "watch":
        try await watch(options)
        exit(0)
    case "info":
        try info(options)
        exit(0)
    case "reset":
        try reset(options)
        exit(0)
    case "set-password":
        try setPassword()
        exit(0)
    case "forget-password":
        forgetPassword()
        exit(0)
    case "unlock-test":
        try unlockTest()
        exit(0)
    case "agent":
        runAgent(options)
    default:
        say("Unknown command: \(command)\n")
        print(usageText)
        exit(2)
    }
} catch {
    say("error: \(error)")
    exit(2)
}
