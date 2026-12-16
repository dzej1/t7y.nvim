# Records demo/t7y.gif with mock data. Run from the repo root:  vhs demo/demo.tape
# Needs: vhs, nvim, logcli, curl, jq, python3

Output demo/t7y.gif

Require nvim
Require logcli

Set Shell bash
Set FontFamily "JetBrains Mono"
Set FontSize 15
Set Width 1440
Set Height 860
Set Padding 18
Set Theme "Catppuccin Mocha"
Set WindowBar Colorful
Set TypingSpeed 45ms

Hide
Type "export PS1='$ ' XDG_STATE_HOME=$(mktemp -d) T7Y_DEMO_PORT=3998" Enter
Type "python3 -I demo/mock_server.py 3998 >/dev/null 2>&1 & sleep 2; clear" Enter
Sleep 3s
Type "nvim -u demo/init.lua +Logs" Enter
Sleep 2.5s
Show

# The query is a normal buffer: append a filter in Vim and run it
Sleep 2.5s
Type "G"
Sleep 300ms
Type "A"
Type ` | level="error"`
Escape
Sleep 500ms
Enter
Sleep 3s

# Jump to the results, find the payment timeout, open the full line (JSON + stack trace)
Tab
Sleep 600ms
Type "?timeout"
Sleep 300ms
Enter
Type "0"
Sleep 800ms
Type "K"
Sleep 4s
Type "q"
Sleep 600ms

# Filter on the requestId under the cursor (\f) ...
Type "0/requestId"
Sleep 300ms
Enter
Sleep 600ms
Type `\f`
Sleep 2.5s

# ... then drop the level filter to see the whole request across services
Tab
Sleep 400ms
Type "2G$F|hD"
Sleep 800ms
Enter
Sleep 4s

# Switch to the metrics view: PromQL with a Braille chart
Type `\t`
Sleep 4.5s

# Open a saved query: an instant table (certificate expiry, soonest first)
Type `\o`
Sleep 1.5s
Type "1"
Enter
Sleep 4s

Hide
Type ":qa!" Enter
Type "kill %1" Enter
