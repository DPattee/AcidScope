import AcidScopeCLICore

@main
struct AcidScopeCLIEntrypoint {
    static func main() async {
        await AcidScopeCommand.main()
    }
}
