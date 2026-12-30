import ArgumentParser
import Foundation
import Testing
@testable import AcidScopeCLICore

struct CLICommandParsingTests {
    private func parse(_ args: [String]) throws -> ParsableCommand {
        try AcidScopeCommand.parseAsRoot(args)
    }

    @Test func parsesCoreCommandsAndGlobalFlags() throws {
        let discover = try #require(try parse(["discover", "--timeout", "3.5", "--json"]) as? DiscoverCommand)
        #expect(discover.timeout == 3.5)
        #expect(discover.globals.json == true)

        let pair = try #require(try parse(["pair", "--host", "192.168.1.20:8765", "--pin", "482910", "--name", "Desk", "--profile", "studio", "--set-default"]) as? PairCommand)
        #expect(pair.globals.host == "192.168.1.20:8765")
        #expect(pair.globals.profile == "studio")
        #expect(pair.pin == "482910")
        #expect(pair.name == "Desk")
        #expect(pair.setDefault == true)

        let status = try #require(try parse(["status", "--host", "http://10.0.0.2:8765", "--token", "abc", "--json"]) as? StatusCommand)
        #expect(status.globals.host == "http://10.0.0.2:8765")
        #expect(status.globals.token == "abc")
        #expect(status.globals.json == true)
    }

    @Test func parsesProfileAndVisualizerCommands() throws {
        let pList = try #require(try parse(["profile", "list"]) as? ProfileListCommand)
        #expect(pList.globals.json == false)

        let pUse = try #require(try parse(["profile", "use", "studio"]) as? ProfileUseCommand)
        #expect(pUse.name == "studio")

        let pRemove = try #require(try parse(["profile", "remove", "studio"]) as? ProfileRemoveCommand)
        #expect(pRemove.name == "studio")

        let vStart = try #require(try parse(["visualizer", "start", "--local", "--ndi"]) as? VisualizerStartCommand)
        #expect(vStart.local == true)
        #expect(vStart.ndi == true)

        let vStop = try #require(try parse(["visualizer", "stop", "--ndi"]) as? VisualizerStopCommand)
        #expect(vStop.local == false)
        #expect(vStop.ndi == true)
    }

    @Test func parsesPresetPlaylistAndTagCommands() throws {
        let list = try #require(try parse(["preset", "list", "--search", "neon", "--fav", "--tag", "retro", "--playlist", "warmup", "--limit", "10", "--offset", "5"]) as? PresetListCommand)
        #expect(list.search == "neon")
        #expect(list.fav == true)
        #expect(list.tag == "retro")
        #expect(list.playlist == "warmup")
        #expect(list.limit == 10)
        #expect(list.offset == 5)

        let next = try #require(try parse(["preset", "next", "--hard"]) as? PresetNextCommand)
        #expect(next.hard == true)

        let prev = try #require(try parse(["preset", "prev"]) as? PresetPrevCommand)
        #expect(prev.hard == false)

        let random = try #require(try parse(["preset", "random", "--fav", "--tag", "tunnel", "--playlist", "late-night", "--hard"]) as? PresetRandomCommand)
        #expect(random.fav == true)
        #expect(random.tag == "tunnel")
        #expect(random.playlist == "late-night")
        #expect(random.hard == true)

        let select = try #require(try parse(["preset", "select", "alpha-wave", "--hard"]) as? PresetSelectCommand)
        #expect(select.preset == "alpha-wave")
        #expect(select.hard == true)

        _ = try #require(try parse(["playlist", "list"]) as? PlaylistListCommand)
        let plUse = try #require(try parse(["playlist", "use", "late-night"]) as? PlaylistUseCommand)
        #expect(plUse.playlist == "late-night")
        _ = try #require(try parse(["playlist", "clear"]) as? PlaylistClearCommand)
        _ = try #require(try parse(["tag", "list"]) as? TagListCommand)
    }

    @Test func parsesPlaybackAudioWatchSnapshotAndCompletions() throws {
        _ = try #require(try parse(["playback", "pause"]) as? PlaybackPauseCommand)
        _ = try #require(try parse(["playback", "resume"]) as? PlaybackResumeCommand)
        _ = try #require(try parse(["playback", "lock"]) as? PlaybackLockCommand)
        _ = try #require(try parse(["playback", "unlock"]) as? PlaybackUnlockCommand)

        let shuffle = try #require(try parse(["playback", "shuffle", "on"]) as? PlaybackShuffleCommand)
        #expect(shuffle.state == .on)

        let dur = try #require(try parse(["playback", "duration", "45"]) as? PlaybackDurationCommand)
        #expect(dur.seconds == 45)

        let soft = try #require(try parse(["playback", "soft-cut", "2.5"]) as? PlaybackSoftCutCommand)
        #expect(soft.seconds == 2.5)

        let beat = try #require(try parse(["playback", "beat", "1.4"]) as? PlaybackBeatCommand)
        #expect(beat.multiplier == 1.4)

        _ = try #require(try parse(["audio", "mute"]) as? AudioMuteCommand)
        _ = try #require(try parse(["audio", "unmute"]) as? AudioUnmuteCommand)

        let watch = try #require(try parse(["watch", "--levels", "--metrics", "--count", "3", "--json"]) as? WatchCommand)
        #expect(watch.levels == true)
        #expect(watch.metrics == true)
        #expect(watch.count == 3)
        #expect(watch.globals.json == true)

        let snap = try #require(try parse(["snapshot", "--width", "640", "-o", "/tmp/out.jpg"]) as? SnapshotCommand)
        #expect(snap.width == 640)
        #expect(snap.output == "/tmp/out.jpg")

        let comp = try #require(try parse(["completions", "powershell"]) as? CompletionsCommand)
        #expect(comp.shell == .powershell)
    }

    @Test func parsesGlobalFlagsBeforeAndBetweenSubcommands() throws {
        let jsonStatus = try #require(try parse(["--json", "status"]) as? StatusCommand)
        #expect(jsonStatus.globals.json == true)

        let hostStatus = try #require(try parse(["--host", "192.168.1.10", "status"]) as? StatusCommand)
        #expect(hostStatus.globals.host == "192.168.1.10")

        let mixedPreset = try #require(try parse(["--host", "192.168.1.10", "preset", "--json", "next", "--hard"]) as? PresetNextCommand)
        #expect(mixedPreset.globals.host == "192.168.1.10")
        #expect(mixedPreset.globals.json == true)
        #expect(mixedPreset.hard == true)

        let presetList = try #require(try parse(["preset", "--json", "list"]) as? PresetListCommand)
        #expect(presetList.globals.json == true)

        let profileDefault = try #require(try parse(["profile", "--json"]) as? ProfileListCommand)
        #expect(profileDefault.globals.json == true)
    }

    @Test func rejectsInvalidArguments() {
        #expect(throws: Error.self) {
            _ = try AcidScopeCommand.parseAsRoot(["playback", "shuffle", "maybe"])
        }
        #expect(throws: Error.self) {
            _ = try AcidScopeCommand.parseAsRoot(["completions", "tcsh"])
        }
        #expect(throws: Error.self) {
            _ = try AcidScopeCommand.parseAsRoot(["preset", "select"])
        }
    }
}
