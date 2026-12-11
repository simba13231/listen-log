#!/data/data/com.termux/files/usr/bin/bash
#
# Termux:Boot starter for listen log.
# install.sh copies this file to ~/.termux/boot/ and fills in the
# folder where the repo lives. Do not run it by hand.
#
termux-wake-lock >/dev/null 2>&1
mkdir -p "$HOME/listen"
nohup "@SCRIPT_DIR@/listen.sh" >> "$HOME/listen/boot.log" 2>&1 &
