# Issue #18, still open: true 16:9 widescreen

**Status:** not started. #18 so far got **Stretch to fill the screen**
(`recomp/patches/gbarecomp-0006-stretch-to-fill.patch`): presentation only, the 240x160 picture
is stretched, nothing more of the level is shown. True widescreen means a wider logical view
(about 284x160 for 16:9) with real game content in the margins.

## What GBARecomp already provides (mechanism only)

- **Opt-in:** `RunOptions::max_view_width` (fixed `--view-width`), `max_resize_view_width` +
  `resize_driven_view` (width follows the window), `extended_view_init` / `extended_view_frame`
  (per-game hooks) in `src/runtime/runtime.h`; ceiling resolved by `resolve_view_geometry()` in
  `src/runtime/view_config.h`. KAMO sets none of them, so every request clamps to 240.
- **PPU margin providers** in `src/gba/gba_ppu.h`: `g_ws_tilemap_provider`,
  `g_ws_obj_margin_provider`, `g_ws_obj_attr_x_provider`, `g_ws_window_x_provider`,
  `g_ws_obj_native_clip`, `g_ws_pillarbox` / `_left` / `_right`. Wide frames are never serialized
  (snapshots crop the native centre), so this stays presentation-only.
- **Online:** `GbaNetplayViewPolicy` (`src/runtime/multiplayer_view.h`); each peer's private
  presentation mirror scopes the provider globals (`multiplayer_view.cpp`). KAMO leaves it at
  `supported = false` (`recomp/src/kamo_game.cpp`), so `--netplay-view 16:9` is refused.
- **Example policy:** Pokémon gen3, `src/presentation/gen3/adaptive_view_plugin.cpp` and the
  `field_view` / `object_view` / `ui_view` files next to it.
- **Rule** (`ENHANCEMENTS.md`, section 3): each game owns camera, tile streaming, spawn and
  culling policy; "unsupported scenes must pillarbox rather than expose stale VRAM".

## Why it cannot just be switched on

Without a Kirby policy the margins show wrapped hardware tilemap columns (stale VRAM) and
sprites the game parks off screen (x >= 240 or < 0), but not the objects the game culls beyond
its 240-pixel view; the HUD stays in the middle. Menus, the map, cutscenes and the sub-games
would need pillarboxing.

## What a Kirby view policy needs (all from the player's own ROM, nothing committed)

1. Margin background tiles from the room data (tile streaming), and the camera clamped at room
   edges.
2. Objects: either extend the game's culling window or accept enemies appearing at the native
   edge; sprite X in the margins through `g_ws_obj_attr_x_provider`.
3. HUD placement, and a scene test that pillarboxes everything that is not a playable room.
4. KAMO: opt in through `RunOptions` (`recomp/src/main.cpp`) and the netplay view policy
   (`kamo_game.cpp`); name tags map X with `rect.width / 240` (`kamo_kirby.cpp`) and would need
   the view width and margins; a view choice in Options.

## Useful with a ROM

- Raw margins, development only: `GBARECOMP_WS_WIP=1`, then
  `KAMO.exe --rom <rom> --view-width 284` (lifts the 240 ceiling for single player).
- Once a policy exists, online determinism: wide peers must end with the same state as native
  ones (`tests/link/view_game_probe.cpp`, `tests/link/view_network_loopback.py --widths 240,284`;
  today KAMO's probe refuses widths above 240).
- Consulting a public decompilation of the game needs the maintainer's approval and a licence
  check first.
