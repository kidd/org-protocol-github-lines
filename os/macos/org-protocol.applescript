-- Handler for org-protocol:// URLs on macOS.
-- install.sh compiles this into EmacsOrgProtocol.app and replaces @EMACSCLIENT@.

property emacsclient : "@EMACSCLIENT@"

on open location theURL
	try
		do shell script quoted form of emacsclient & " -n " & quoted form of theURL
	on error
		-- No server yet: start Emacs, wait for its server, try again.
		tell application "Emacs" to activate
		repeat 30 times
			delay 0.5
			try
				do shell script quoted form of emacsclient & " -e t"
				exit repeat
			end try
		end repeat
		do shell script quoted form of emacsclient & " -n " & quoted form of theURL
	end try
	tell application "Emacs" to activate
end open location

on run
	display dialog "EmacsOrgProtocol opens org-protocol:// links with emacsclient. There is nothing to do when you open it yourself." buttons {"OK"} default button "OK"
end run
