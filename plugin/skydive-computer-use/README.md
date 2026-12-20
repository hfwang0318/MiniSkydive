# MiniSkydive Computer Use — Portable Plugin & Universal Skill

Package of **MiniSkydive**'s native **macOS**, **Windows 10/11**, and **Android Phone (ADB)** control capabilities as a standard **MCP Stdio Server (`skydive-agent-mcp`)** + **Universal Agent Skill (`SKILL.md`)** + **Antigravity Plugin (`plugin.json`)**.

Works across **Antigravity**, **Codex CLI**, **Claude Code**, **Cursor**, and **any MCP-compatible agent harness**.

## Quick Install

**macOS / Linux** (from repository root after `./install.sh`):

```bash
# Install into Antigravity (~/.gemini/config/plugins/skydive-computer-use)
./plugin/install_plugin.sh --antigravity

# Install universal skill for Codex (~/.codex/skills/skydive-computer-use)
./plugin/install_plugin.sh --codex

# Install universal skill for Claude Code / generic harness (~/.claude/skills/skydive-computer-use)
./plugin/install_plugin.sh --claude

# Install everywhere at once
./plugin/install_plugin.sh --all
```

**Windows 10/11 (PowerShell)** (after `windows\install_windows.bat` or `MiniSkydive-Windows-x64-Setup.exe`):

```powershell
powershell -ExecutionPolicy Bypass -File .\plugin\install_plugin.ps1 -Mode all
```

## Generic MCP Server Config (Codex / Claude Code / Any MCP Harness)

**macOS JSON (`mcp_config.json`):**
```json
{
  "mcpServers": {
    "skydive-computer-use": {
      "command": "/path/to/MiniSkydive/.venv/bin/skydive-agent-mcp",
      "args": []
    }
  }
}
```

**Windows JSON (`mcp_config.json`):**
```json
{
  "mcpServers": {
    "skydive-computer-use": {
      "command": "C:\\Users\\YOU\\AppData\\Local\\Programs\\MiniSkydive\\.venv\\Scripts\\skydive-agent-mcp.exe",
      "args": []
    }
  }
}
```

**TOML (`~/.codex/config.toml`):**
```toml
[mcp_servers.skydive-computer-use]
command = "/path/to/MiniSkydive/.venv/bin/skydive-agent-mcp"
args = []
```

> **Android Phone Tip:** Pass `"target": "phone"` (and optional `"adb_serial"`) in `computer_screenshot` / `computer_action` / `computer_open`, or set environment variable `SKYDIVE_TARGET=phone` on the MCP server to default all tool calls to a USB/wireless ADB Android device.
