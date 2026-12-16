#!/bin/sh

set -u

HELPER_LABEL="net.breatheoften.macstats.SMC.Helper"
AGENT_LABEL="net.breatheoften.macstats"

if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    HOME=$(dscl . -read "/Users/$SUDO_USER" NFSHomeDirectory | awk '{print $2}')
fi

run_as_user() {
    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
        sudo -u "$SUDO_USER" "$@"
    else
        "$@"
    fi
}

echo "Uninstalling macmon..."

run_as_user osascript -e 'quit app "macmon"' >/dev/null 2>&1 || true

echo "Removing the launch agent..."
if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    GUI_UID=$(id -u "$SUDO_USER")
else
    GUI_UID=$(id -u)
fi
run_as_user launchctl bootout "gui/$GUI_UID/$AGENT_LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"

echo "Removing the SMC helper (administrator privileges are required)..."
sudo launchctl bootout "system/$HELPER_LABEL" 2>/dev/null || true
sudo launchctl unload "/Library/LaunchDaemons/$HELPER_LABEL.plist" 2>/dev/null || true
sudo rm -f "/Library/LaunchDaemons/$HELPER_LABEL.plist"
sudo rm -f "/Library/PrivilegedHelperTools/$HELPER_LABEL"

for app in "/Applications/macmon.app" "$HOME/Applications/macmon.app"; do
    if [ -d "$app" ]; then
        echo "Removing $app..."
        sudo rm -rf "$app"
    fi
done

echo "Removing application data and preferences..."
rm -rf "$HOME/Library/Application Support/net.breatheoften.macstats"
rm -rf "$HOME/Library/Containers/net.breatheoften.macstats.Widgets"
rm -rf "$HOME/Library/Group Containers/"*.net.breatheoften.macstats.widgets
run_as_user defaults delete net.breatheoften.macstats >/dev/null 2>&1 || true
run_as_user defaults delete net.breatheoften.macstats.Widgets >/dev/null 2>&1 || true
rm -f "$HOME/Library/Preferences/net.breatheoften.macstats.plist"
rm -f "$HOME/Library/Preferences/net.breatheoften.macstats.Widgets.plist"

echo "macmon has been uninstalled."
