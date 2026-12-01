#!/bin/sh
# Build and register a tiny app that handles org-protocol:// URLs on macOS.
#
#   ./install.sh                                   # ~/Applications/EmacsOrgProtocol.app
#   APP=/Applications/EmacsOrgProtocol.app ./install.sh
#   EMACSCLIENT=/opt/homebrew/bin/emacsclient ./install.sh
set -eu

here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
APP=${APP:-$HOME/Applications/EmacsOrgProtocol.app}

if [ -z "${EMACSCLIENT:-}" ]; then
    for c in /Applications/Emacs.app/Contents/MacOS/bin/emacsclient \
             /opt/homebrew/bin/emacsclient /usr/local/bin/emacsclient; do
        if [ -x "$c" ]; then EMACSCLIENT=$c; break; fi
    done
fi
if [ -z "${EMACSCLIENT:-}" ]; then
    EMACSCLIENT=$(command -v emacsclient || true)
fi
[ -n "$EMACSCLIENT" ] || { echo "emacsclient not found; set EMACSCLIENT=/path/to/emacsclient" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed "s|@EMACSCLIENT@|$EMACSCLIENT|" "$here/org-protocol.applescript" > "$tmp/handler.applescript"

case "$APP" in *.app) ;; *) echo "APP must end in .app" >&2; exit 1 ;; esac
mkdir -p "$(dirname "$APP")"
rm -rf "$APP"
osacompile -o "$APP" "$tmp/handler.applescript"

plist="$APP/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "$1" "$plist"; }
pb "Delete :CFBundleIdentifier" 2>/dev/null || true
pb "Add :CFBundleIdentifier string org.gnu.Emacs.org-protocol"
pb "Add :LSUIElement bool true"
pb "Add :CFBundleURLTypes array"
pb "Add :CFBundleURLTypes:0 dict"
pb "Add :CFBundleURLTypes:0:CFBundleURLName string org-protocol"
pb "Add :CFBundleURLTypes:0:CFBundleURLSchemes array"
pb "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string org-protocol"

# Editing Info.plist breaks osacompile's ad-hoc signature.
codesign --force --sign - "$APP"

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"

echo "Installed $APP (emacsclient: $EMACSCLIENT)"
echo "Test it with:"
echo "  open 'org-protocol://github-lines?repo=kidd/org-protocol-github-lines&file=README.org&line=10'"
