import Foundation

public enum PowerShellCompletions: Sendable {
    public static func generate(commandName: String = "acidscope") -> String {
        """
        # PowerShell argument completer for \(commandName)
        Register-ArgumentCompleter -Native -CommandName '\(commandName)' -ScriptBlock {
            param($wordToComplete, $commandAst, $cursorPosition)

            $elements = @($commandAst.CommandElements | ForEach-Object { $_.Extent.Text })
            $globalFlags = @('--host', '--profile', '--token', '--json', '--version', '--help', '-h')

            $subcommands = @{
                '' = @('discover', 'pair', 'profile', 'status', 'visualizer', 'preset', 'playlist', 'tag', 'playback', 'audio', 'watch', 'snapshot', 'completions')
                'discover' = @('--timeout')
                'pair' = @('--pin', '--name', '--uri', '--set-default')
                'profile' = @('list', 'use', 'remove')
                'visualizer' = @('start', 'stop')
                'visualizer start' = @('--local', '--ndi')
                'visualizer stop' = @('--local', '--ndi')
                'preset' = @('list', 'next', 'prev', 'random', 'select')
                'preset list' = @('--search', '--fav', '--tag', '--playlist', '--limit', '--offset')
                'preset next' = @('--hard')
                'preset prev' = @('--hard')
                'preset random' = @('--fav', '--tag', '--playlist', '--hard')
                'preset select' = @('--hard')
                'playlist' = @('list', 'use', 'clear')
                'tag' = @('list')
                'playback' = @('pause', 'resume', 'lock', 'unlock', 'shuffle', 'duration', 'soft-cut', 'beat')
                'playback shuffle' = @('on', 'off')
                'audio' = @('mute', 'unmute')
                'watch' = @('--levels', '--metrics', '--count')
                'snapshot' = @('--width', '--output', '-o')
                'completions' = @('zsh', 'bash', 'fish', 'powershell')
            }

            $valueFlags = @('--host', '--profile', '--token', '--timeout', '--pin', '--name', '--uri', '--search', '--tag', '--playlist', '--limit', '--offset', '--count', '--width', '--output', '-o')
            $words = @()
            for ($i = 1; $i -lt $elements.Count; $i++) {
                $el = $elements[$i]
                if ($el -eq $wordToComplete) { continue }
                if ($valueFlags -contains $el) {
                    $i++
                    continue
                }
                if ($el.StartsWith('-')) { continue }
                $words += $el
            }

            $key = ($words -join ' ')
            $candidates = @()
            if ($subcommands.ContainsKey($key)) {
                $candidates += $subcommands[$key]
            } elseif ($words.Count -ge 1 -and $subcommands.ContainsKey($words[0])) {
                $candidates += $subcommands[$words[0]]
            }
            $candidates += $globalFlags

            $candidates |
                Where-Object { $_ -like "$wordToComplete*" } |
                Sort-Object -Unique |
                ForEach-Object {
                    [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
                }
        }
        """
    }
}
