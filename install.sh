#!/bin/sh
# Builds Claude Buddy, installs the Claude Code hooks, and (optionally) starts it at login.
#   ./install.sh            build + hooks + launch
#   ./install.sh --login    also start Claude Buddy automatically when you log in
#   ./install.sh --uninstall
set -e
cd "$(dirname "$0")"
HOOK_DIR="$HOME/.claude/claudebar"
SETTINGS="$HOME/.claude/settings.json"
# Every Claude Code profile gets the hooks: ~/.claude, plus the other config folders in your home
# folder that you use through CLAUDE_CONFIG_DIR (~/.claudework and the like). They all report to
# the one ~/.claude/claudebar folder, so Claude Buddy shows the sessions of every account together.
profiles() {
  echo "$SETTINGS"
  for d in "$HOME"/.claude?*; do
    case "${d##*/.claude}" in *[!A-Za-z0-9_]*) continue ;; esac
    [ -f "$d/settings.json" ] && echo "$d/settings.json"
  done
}
AGENT="$HOME/Library/LaunchAgents/com.touchbarclaude.app.plist"

if [ "$1" = "--uninstall" ]; then
  profiles | while IFS= read -r one; do [ -f "$one" ] || continue; python3 - "$one" remove <<'PY'
import json, sys
p = sys.argv[1]
s = json.load(open(p))
hooks = s.get("hooks", {})
for ev in list(hooks):
    hooks[ev] = [g for g in hooks[ev] if not any("claudebar-hook" in h.get("command", "") for h in g.get("hooks", []))]
    if not hooks[ev]: del hooks[ev]
if not hooks: s.pop("hooks", None)
if "claudebar" in s.get("statusLine", {}).get("command", ""): s.pop("statusLine")
json.dump(s, open(p, "w"), indent=2)
PY
  done
  launchctl unload "$AGENT" 2>/dev/null || true
  rm -f "$AGENT"; pkill -x ClaudeBuddy || true; pkill -x TouchbarClaude || true
  rm -rf "$HOOK_DIR"
  [ -f build/installed-path ] && rm -rf "$(cat build/installed-path)"
  rm -rf "/Applications/Touchbar Claude.app" "$HOME/Applications/Touchbar Claude.app"
  echo "Claude Buddy removed."
  exit 0
fi

./build.sh
APP_PATH="$(cat build/installed-path)"
mkdir -p "$HOOK_DIR"
cp hooks/claudebar-hook.sh "$HOOK_DIR/claudebar-hook.sh"
chmod +x "$HOOK_DIR/claudebar-hook.sh"
cp hooks/claudebar-statusline.sh "$HOOK_DIR/claudebar-statusline.sh"
chmod +x "$HOOK_DIR/claudebar-statusline.sh"

profiles | while IFS= read -r one; do
[ -f "$one" ] && cp "$one" "$one.claudebar-backup"
python3 - "$one" <<'PY'
import json, os, sys
p = sys.argv[1]
s = json.load(open(p)) if os.path.exists(p) else {}
cmd = lambda st: '"$HOME/.claude/claudebar/claudebar-hook.sh" ' + st
wanted = [
    ("SessionStart", None, "idle"),
    ("UserPromptSubmit", None, "working"),
    ("PreToolUse", "*", "working"),
    ("PostToolUse", "*", "working"),
    ("Notification", "permission_prompt", "waiting"),
    ("PermissionRequest", "*", "waiting"),
    ("Elicitation", None, "asking"),
    ("ElicitationResult", None, "working"),
    ("PostToolUseFailure", "*", "working"),
    ("Stop", None, "done"),
    ("SessionEnd", None, "end"),
]
hooks = s.setdefault("hooks", {})
for ev, matcher, st in wanted:
    groups = [g for g in hooks.get(ev, []) if not any("claudebar-hook" in h.get("command", "") for h in g.get("hooks", []))]
    g = {"hooks": [{"type": "command", "command": cmd(st), "timeout": 5}]}
    if matcher: g = {"matcher": matcher, **g}
    groups.append(g)
    hooks[ev] = groups
# Status line: only claim it if you don't already have one (it prints nothing).
if "statusLine" not in s:
    s["statusLine"] = {"type": "command", "command": '"$HOME/.claude/claudebar/claudebar-statusline.sh"'}
elif "claudebar" not in s["statusLine"].get("command", ""):
    print("You already have a statusLine, so plan usage % won't be shown on the Touch Bar.")
json.dump(s, open(p, "w"), indent=2)
print("Hooks installed in", p)
PY
done

if [ "$1" = "--login" ]; then
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.touchbarclaude.app</string>
  <key>ProgramArguments</key><array><string>$APP_PATH/Contents/MacOS/ClaudeBuddy</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
  launchctl unload "$AGENT" 2>/dev/null || true
  launchctl load "$AGENT"
  echo "Claude Buddy will start at login."
fi

pkill -x ClaudeBuddy 2>/dev/null || true
pkill -x TouchbarClaude 2>/dev/null || true   # the old name
sleep 0.5
open "$APP_PATH"
echo "Claude Buddy is running. Look at your Touch Bar, or the top of your screen."
