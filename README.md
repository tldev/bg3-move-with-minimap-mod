# Move With Minimap

A Baldur's Gate 3 mod that lets you left-click on the minimap to walk to that location. The character you're currently controlling pathfinds to the click point.

## Disclaimer

I've done my best to retain normal vanilla behavior — clicks to unreachable locations, during combat, in dialog, on dead characters, or that would walk you through another party's combat zone are all blocked. But the underlying API (`Osi.CharacterMoveToPosition`) is designed for scripting NPCs, not for controlling players. Vanilla in-world click-to-move uses a different engine path (`InputController` / `CharacterTask_MoveTo`) that the Script Extender does not currently expose to Lua, so we can't tap into it directly.

That means the mod layers rules on top of a primitive that bypasses player-input rules, and edge cases will inevitably slip through — there will be moments where you can move in ways vanilla wouldn't allow. Treat this as an interesting proof of concept; I'd discourage relying on it for a serious playthrough.

## What it does

- Left-click on the minimap; the character you're piloting walks to that point.
- Clicks are gated through BG3's pathfinder. Water, walls, void, and unreachable spots are dropped — the character doesn't teleport.
- Click again mid-walk supersedes the destination; rapid clicks track the latest.
- In multi-floor scenes, the destination resolves to the floor closest to your character's current height (clicking under a balcony walks you on the ground level, not onto the balcony).
- The active character is whichever you're currently controlling. Switching control mid-session works.
- When chain mode is on, the rest of the party auto-follows the leader (engine behavior, no extra code).
- Clicks are dropped (not queued) during pause, dialog, cutscenes, combat, and when the active character is dead or downed.

## Requirements

- **Baldur's Gate 3** Patch 8 or later (tested on Patch 8).
- **[BG3 Script Extender](https://github.com/Norbyte/bg3se)** v16+ (the `DWrite.dll` updater installed in the BG3 `bin/` directory).
- A mod loader that handles `.pak` mods — **[BG3 Mod Manager](https://github.com/LaughingLeader/BG3ModManager)** is the standard.

## Install

1. Build or download `MoveWithMinimap.pak`.
2. Copy it to `%LOCALAPPDATA%/Larian Studios/Baldur's Gate 3/Mods/`.
3. Enable in BG3 Mod Manager (or via the in-game Mod Manager: Main Menu → Mods).
4. Launch BG3 through Steam, load a save.

## Build from source

Requires [LSLib](https://github.com/Norbyte/LSLib)'s `Divine.exe` CLI:

```bash
# Default location: C:/tools/LSLib/Packed/Tools/Divine.exe
# Override via DIVINE_EXE env var if elsewhere
scripts/build-pak.sh
```

Output: `build/MoveWithMinimap.pak`.

## Known limitations

- Minimap (corner HUD) only. The fullscreen world map (M key) isn't hooked.
- Online multiplayer is untested. The server resolves each user's currently-piloted character via `Osi.GetCurrentCharacter`, and there's no client-supplied actor field to spoof, so the design should hold up — but no one's verified it on a live co-op session.
- Couch co-op (multiple users on the same peer) is not handled — the actor resolution always picks the first user on the peer.
- Druid wild-shape and large summons may have clicks rejected by the pathfinder because their larger collision footprint can't reach the destination. Auth-side passes; pathfind-side fails.
- Fog-of-war click gating is not implemented. You can click into unrevealed areas.

## Project layout

- `mod/` — the mod source (loaded by Divine.exe to build the `.pak`).
- `scripts/build-pak.sh` — `Divine.exe` wrapper.
- `CLAUDE.md` — operating instructions for the AI assistant developing this repo.

## License

[MIT](LICENSE).
