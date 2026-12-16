#!/bin/zsh
# Starts `dualsense-bt serve` at login and keeps it running: ./agent.sh on | off | status. Log: ~/Library/Logs/dualsense-bt.log
here=${0:A:h}
label=local.dualsense-bt.serve
plist=~/Library/LaunchAgents/$label.plist
case $1 in
on)
    [ -x $here/dualsense-bt ] || { echo "Build first: make"; exit 1; }
    cat > $plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>$here/dualsense-bt</string><string>serve</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ThrottleInterval</key><integer>10</integer>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardOutPath</key><string>$HOME/Library/Logs/dualsense-bt.log</string>
    <key>StandardErrorPath</key><string>$HOME/Library/Logs/dualsense-bt.log</string>
</dict>
</plist>
PLIST
    launchctl bootout gui/$(id -u)/$label 2>/dev/null
    # bootout returns before the old copy is gone; bootstrapping too early fails with error 5.
    for i in {1..50}; do launchctl print gui/$(id -u)/$label >/dev/null 2>&1 || break; sleep 0.1; done
    launchctl bootstrap gui/$(id -u) $plist && echo "On: starts at login. The first time, allow the microphone when macOS asks."
    ;;
off)
    launchctl bootout gui/$(id -u)/$label 2>/dev/null
    rm -f $plist
    echo "Off."
    ;;
*)
    if launchctl print gui/$(id -u)/$label >/dev/null 2>&1; then echo "On. Log: ~/Library/Logs/dualsense-bt.log"; tail -3 ~/Library/Logs/dualsense-bt.log 2>/dev/null
    else echo "Off. ./agent.sh on starts dualsense-bt serve at login."; fi
    ;;
esac
