import ArgumentParser

@main
struct MDSign: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "mdsign")
}
