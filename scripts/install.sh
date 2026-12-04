#!/bin/sh
# Builds the three programs and installs them for this user:
#   status          in ~/.local/bin, the command you type;
#   banner, prompt  in ~/.local/libexec/macos-terminal-setup, run by the shell.
# Nothing is installed outside the home folder and nothing needs sudo.
set -eu

cd "$(dirname "$0")/.."
swift build -c release

commands="$HOME/.local/bin"
helpers="$HOME/.local/libexec/macos-terminal-setup"
install -d "$commands" "$helpers"
install -m 755 .build/release/status "$commands/status"
install -m 755 .build/release/banner .build/release/prompt "$helpers/"

echo "Installed status in $commands, and banner and prompt in $helpers."
