import AgentDeckCore

@main
struct AgentDeckMain {
    @MainActor
    static func main() {
        AgentDeckRuntime.runMain()
    }
}
