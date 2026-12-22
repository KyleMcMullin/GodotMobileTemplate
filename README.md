# GodotMobileTemplate

A portrait mobile-game starter for **Godot 4.8** with menus, audio controls,
optional analytics, and Google Play and App Store integrations.

## Start a project

1. Select **Use this template** on GitHub, run `python3 scripts/install_addons.py`
   from the repository root, then open `godot-mobile-template/project.godot` in
   Godot 4.8. See [Native addons](#native-addons).
2. Set your project name, icon, and version in Project Settings. Use a unique name
   so the game has its own save directory.
3. Set your privacy-policy and terms URLs in
   [`globals/app_config.gd`](godot-mobile-template/globals/app_config.gd).
   Replace the sample policy text, company splash, and credits.
4. Add your gameplay screens and configure the integrations you need below.
5. Run `./run_tests.sh` from the repository root.
6. Generate export presets through **Project → Export**. The included
   `export_presets.cfg` is a placeholder that must be configured before exporting.

## Features and customization

- **Menus:** splash, age-group entry, policy acceptance, Settings, Privacy,
  analytics preferences, deletion confirmation, and Credits.
- **Navigation:** register screens in `ScreenSwitcher.SCREEN` and `SCREEN_PATHS`.
  Use `switch_screen_transition()` to navigate and `go_back_transition()` to
  return. Add root screens to `ROOT_SCREENS` to reset navigation history.
- **Audio:** register tracks and effects in `AudioManager.SONG_ASSETS` and
  `SFX_ASSETS`. Settings persist master sound, music, and effects preferences.
- **Layout:** portrait 506 × 900 viewport with expanding canvas and touch emulation.
  Adapt layouts and safe-area handling to your game.
- **Input:** `DirectionalSwipe` detects four-way swipes. Instance
  `menus/components/masked_button.tscn` over custom visuals to define a tap target,
  then connect its `pressed` signal.

Paths above are relative to `godot-mobile-template/`.

## Saves

`SaveManager` ([`globals/save_manager.gd`](godot-mobile-template/globals/save_manager.gd)) keeps game
progress in `user://saves/`, apart from settings in `user_config.cfg`. Wiping a save
never resets volume or language, and changing a setting never touches progress.

Nodes keep their own data. A saveable node registers in `_ready()` and implements two
methods:

```gdscript
func _ready() -> void:
	SaveManager.register(self)            # or register(self, true) for profile data

func get_save_data() -> Dictionary:
	return {"best_score": best_score}

func load_save_data(data: Dictionary) -> void:  # {} means a new game
	best_score = data.get("best_score", 0)
```

`GameState` ([`globals/game_state.gd`](godot-mobile-template/globals/game_state.gd)) is the starting
point. It saves every script variable through `SaveManager.capture_properties()`, so
adding progress means adding a variable. It loads the save at boot. It is written when
the app is paused or closed, every `AUTOSAVE_INTERVAL` seconds after
`SaveManager.mark_dirty()`, and whenever you call `SaveManager.save_game()`.

- **Slots and profile:** one file per slot (`main` by default), plus one profile file
  shared by every slot. Use the profile for lifetime stats and unlocks.
- **Crash-safe writes:** every write goes to a temp file and is renamed into place,
  and the previous copy is kept as `.bak`. A damaged save loads from the backup.
  `SafeFile` ([`utils/safe_file.gd`](godot-mobile-template/utils/safe_file.gd)) does the same for any
  other file.
- **Types survive:** ints stay ints, and `Vector2`, `Color` and nested arrays come back
  exact. Objects are never saved or decoded, so save paths or ids instead.
- **Versions:** bump `SAVE_VERSION` when the data changes shape, and add a step to
  `_migrate()`. A save from a newer build is refused rather than half-loaded.
- **Data deletion:** Privacy > Delete my data also deletes every save and the profile.

The design follows patterns from earlier games: the temp-file swap from HueBlend and
Ads: The Game, the version check and property capture from Ads: The Game, the stats kept
apart from settings in TicTacGlow, and the `saved_at` timestamp from Spend1Trillion.

## Localization

Scenes and `tr("...")` calls are written in English. Each
`localization/<locale>.po` maps that text to another language, and anything not yet
translated falls back to English. Godot retranslates Controls by itself. Text a
script builds with `tr()` should be rebuilt on `NOTIFICATION_TRANSLATION_CHANGED`.

- `Localization` ([`globals/localization.gd`](godot-mobile-template/globals/localization.gd)) picks the
  language in this order: the player's choice from Settings > Language, the store's
  language, the system language, then English. It only offers languages that have a
  `.po` file loaded.
- **Add a language:** copy `localization/messages.pot` to `localization/fr.po`, set
  `"Language: fr\n"` in its header, and translate it. Then add it under Project
  Settings > Localization > Translations.
- **Keep translations current:** `python3 scripts/update_translations.py` rewrites
  `messages.pot` from the scenes and scripts and lists the strings each `.po` is
  missing. `--merge` appends the missing entries to each `.po`. `./run_tests.sh` warns
  about gaps, and fails on them with `STRICT_TRANSLATIONS=1`.
- `es.po` is a complete Spanish example. Keep it, or delete it and remove it from
  Project Settings.
- For Chinese, Japanese or Korean, add a font with those glyphs to the theme as a
  fallback. Godot's default font doesn't have them.

## Dev menu

`DevMenu` ([`globals/dev_menu.gd`](godot-mobile-template/globals/dev_menu.gd)) is a
popover of test switches that each game registers at runtime. Use it instead of adding
temporary "enable Pro" buttons and deleting them before release.

| Open with | |
| --- | --- |
| Keyboard | <kbd>`</kbd> or <kbd>F12</kbd> |
| Controller | Back + Start together; A selects, B closes |
| Touch | Three-finger tap, or five quick taps in the top-left corner (for simulators) |

Register commands from your autoloads or screens. Each call returns the command, so
options chain:

```gdscript
# An entitlement that reads the override, so it never writes to the real save
DevMenu.toggle(&"pro", "Pro unlocked").in_section("Store").hotkey(KEY_P) \
	.on_change(func(_on: bool) -> void: pro_changed.emit(has_pro()))

func has_pro() -> bool:
	return _owns_pro or DevMenu.is_on(&"pro")

DevMenu.choice(&"difficulty", "Difficulty", ["Easy", "Normal", "Hard"], "Normal")
DevMenu.slider(&"spawn_rate", "Spawn rate", 0.0, 3.0, 0.1, 1.0).on_change(_set_spawn_rate)
# Cheats for one screen disappear when the screen is freed
DevMenu.action("Skip level", _win).owned_by(self).then_close()
DevMenu.watch("Seed", func() -> int: return _seed)
# Destructive actions need a second tap within 3 seconds
DevMenu.action("Delete cloud save", _delete_cloud_save).confirm()
# A log, newest first; tap a line to read all of it
DevMenu.feed(&"economy", "Coin changes")
DevMenu.append(&"economy", "+50 coins · level reward")
```

- **Values** are saved in `user://dev_menu.cfg`, away from the player's save, and are
  reapplied when the command registers again. Use `.session_only()` for values that
  should reset on restart. **Reset** in the menu clears them all.
- **Reading values:** `DevMenu.is_on(id)` or `DevMenu.value(id, fallback)`. Listen for
  changes with `.on_change()` or the `value_changed` signal.
- **Overlays** draw above everything, including the open menu: **Show FPS**
  (<kbd>F3</kbd>; frame rate, frame time and a frame-time graph), **Show touches**
  (for screen recordings), and **Show safe area** (notch and home-indicator insets).
- **Store & ads:**
  - **Purchases** plays every `PlatformServices.purchase()` out as *Succeed*,
    *Cancel*, *Fail* or *Pending*, on any platform, including desktop. A success runs
    `PlatformServices.grant_purchase()` and is saved like a real purchase.
    **Refund all purchases** takes everything back through `revoke_purchase()`.
    `PlatformServices.get_display_price()` returns a placeholder price meanwhile.
  - **Rewarded ads** answers `AdManager.show_rewarded_ad()` with an instant *Grant*, a
    *Fake ad* (watch 3 seconds to earn it, or close it early to skip), or *No fill*
    (`rewarded_ad_unavailable`).
- **Clock:** an offset from −7 to +30 days, with **+1 hour** and **+1 day**. Read
  time with `DevMenu.unix_time()` instead of `Time.get_unix_time_from_system()` for
  daily rewards, streaks and timers; release builds get the real time.
- **Analytics:** whether PostHog is sending and why not, plus a log of every
  `PostHog.capture()` call with its properties. Events that weren't sent are greyed out.
- **System:**
  - game speed (<kbd>F2</kbd> cycles it)
  - mute all audio (<kbd>F4</kbd>; uses the Master bus and leaves saved audio settings
    alone)
  - **Age group**: play as a child or an adult regardless of the saved age-gate
    answer, which is never changed. Services that started at launch, like Game Center
    sign-in, keep the state they started with.
  - readouts for the current screen, device and display size
  - **Erase all data**, which empties `user://` to simulate a fresh install, then
    restarts on desktop or quits on mobile.
- **While open**, the game is paused. A pill at the top of the screen lists any active
  overrides, so a forgotten "2× speed" is visible; tap it to open the menu. Use
  `.no_badge()` for switches that are visible on their own, like the overlays.
- **Release exports** ignore every trigger, never read the saved file, and return each
  command's default, so registration code can stay in shipping builds. To keep the
  menu in a release build for testers, add the custom feature `dev_menu` to that
  export preset.

## Mobile integrations

Bundled versions: **AdMob 5.1.0**, **Godotx RevenueCat 2.6.0** (RevenueCat
Android SDK 10.14.1, iOS SDK 5.81.1), and **Play Games Services 3.4.0**. Installed
by script: **GodotApplePlugins build-a66f619** (StoreKit review prompt, Game Center,
iCloud key-value storage) and RevenueCat's iOS frameworks. PostHog uses a
locally adapted integration. Third-party licenses ship in `licenses/`; see [Licenses](#licenses).

### Native addons

`scripts/install_addons.py` downloads the SDKs pinned in
`scripts/native_addons.json`, checks each archive's SHA-256, and installs it into
`addons/`, or the entry's `dest` folder: RevenueCat's iOS plugin goes to
`ios/plugins/revenue_cat/`. The folders are gitignored because the Apple runtime
alone is about 250 MB and RevenueCat's iOS frameworks about 1 GB.
`ios/plugins/.gdignore` keeps the editor from importing them; Godot's iOS export
reads that folder straight from disk. RevenueCat's editor plugin
(`addons/godotx_revenue_cat/`) and Android library (`android/revenue_cat/`) are
small and committed, so Android builds need no install step. Keep them at the same
release as the manifest entry when upgrading. Archives are cached in `~/.cache/godot-native-addons`, so reinstalling
works offline.

```bash
python3 scripts/install_addons.py          # install missing or outdated addons
python3 scripts/install_addons.py --check  # exit 1 unless all are installed
```

The project opens, runs, and passes its tests without them. iOS purchases, the
review prompt and Game Center are then unavailable, and an iOS export logs
`App Store export: missing ...`. Godot cannot fail an export from a plugin, so any
pipeline that exports iOS must run the installer first. To upgrade, change the URL,
version, and `sha256` in the manifest together.

GodotApplePlugins removed its GitHub releases, so the manifest downloads an
unchanged copy from this repository's
[`native-addons-mirror`](https://github.com/KyleMcMullin/GodotMobileTemplate/releases/tag/native-addons-mirror)
release.

### Ads

Set your AdMob app IDs in Project Settings under
`admob/general/android/app_id` and `admob/general/ios/app_id`. Download matching
native packages through **AdMob → Android/iOS → Download & Install**. The iOS
package adds Google's SKAdNetwork list to `Info.plist`.

The native `bin/` directories are ignored by default. Include the required
binaries in your repository or build pipeline before exporting with AdMob.

Add rewarded placements to `AdManager.REWARDED_AD` and `REWARDED_AD_UNIT_IDS`.
Pass an earned-reward callback to `show_rewarded_ad()` and connect
`rewarded_ad_unavailable` to your failure feedback. Desktop, development, and
purchased ad-free sessions grant the reward directly. Privacy includes a UMP
consent-management entry point when available.

### Purchases

Google Play and App Store purchases both run through
[RevenueCat](https://www.revenuecat.com), using the `RevenueCat` autoload
(`globals/revenue_cat.gd`) and the
[Godotx RevenueCat](https://github.com/godot-x/revenuecat) plugin. It replaced the
Play Billing addon, which can't share a build with it: both bring Google's billing
library, and Gradle keeps only the newer one.

To set it up:

1. In RevenueCat, create a project with a Play Store app and an App Store app.
   Upload the Play service-account JSON and the App Store In-App Purchase key there.
2. Paste the public SDK keys (`goog_...`, `appl_...`) into
   `AppConfig.REVENUECAT_API_KEY_ANDROID` and `REVENUECAT_API_KEY_IOS`. Purchases
   stay off until they're set. Never use the secret key in the game.
3. Register each product in `PlatformServices.PURCHASE` and `PURCHASE_STRINGS`, with
   the same product ID in Play Console, App Store Connect and RevenueCat.
4. For each non-consumable or subscription, create a RevenueCat entitlement, attach
   the product to it, and map it in `PlatformServices.PURCHASE_ENTITLEMENTS`. Leave
   consumables out of that map.

Grant each product in `PlatformServices.grant_purchase()`. Purchases, restores and the
dev menu's simulated purchases all call it, and the included handler is a commented
ad-free example. An entitlement product is granted whenever RevenueCat reports its
entitlement active: at launch, after a purchase or restore, and when it's bought on
another device. It is granted once per session, so its reward must tolerate being
granted again at the next launch. A consumable is granted once for each successful
purchase.

RevenueCat never revokes. It reports an offline launch the same way as a missing
entitlement, so revoking would take paid unlocks from offline players. Your save
holds what was bought. `revoke_purchase()` remains for the dev menu's **Refund all
purchases**, and for your own refund handling if you add it.

For store UI, connect to `PlatformServices.purchase_granted`, `purchase_cancelled`,
`purchase_failed`, `purchase_pending` and `purchase_revoked`. Each one passes the
product id. `RevenueCat.prices_loaded` fires once localized prices arrive, and then
`PlatformServices.get_display_price()` returns them for a custom store screen.

`PlatformServices.purchase()`, `restore_purchases()`, and `request_review()`
route to the current store. Settings shows **Restore Purchases** once
`PURCHASE_STRINGS` has entries, and reports the result from
`RevenueCat.restore_finished`. App Review rejects iOS games that sell
non-consumables without a restore control. Debug builds turn on RevenueCat's debug
logging.

`purchase()` buys by product ID. A Google Play subscription with more than one base
plan needs the plugin's `purchase_package()` instead; see
`addons/godotx_revenue_cat/README.md`. The plugin can also show RevenueCat's hosted
paywalls (`present_paywall()`).

### Play Games

Configure Play Games authentication and set your Game ID in
**Project → Export → Android → godot_play_game_services/game_id**. Register
achievement IDs, leaderboard IDs, and game-specific cloud snapshots in
`GooglePlayServices`. Built-in config sync transfers audio preferences only.

### iOS: App Store, Game Center, and iCloud

`AppleStoreKit` (the review prompt) and `AppleGameServices` (Game Center and iCloud)
mirror the Google Play autoloads, and `PlatformServices` routes to them on iOS. They
start only on iOS. They reach GodotApplePlugins at runtime, so Android builds compile
without it.

- **Purchases:** run through RevenueCat, as on Android (see [Purchases](#purchases)).
  `AppleStoreKit` never starts StoreKit's transaction listener, which would finish
  transactions before RevenueCat could record them.
- **Game Center:** authenticates at launch for adult sessions, including right
  after the first-launch age gate. Child sessions never sign in. Register IDs in
  `AppleGameServices.ACHIEVEMENT_IDS` and `LEADERBOARD_IDS`. Incremental
  achievements also need a total step count in `ACHIEVEMENT_STEPS`, because
  Game Center tracks percent complete. `set_access_point_active()` toggles the
  Game Center access point.
- **iCloud:** audio preferences sync through iCloud key-value storage and need no
  Game Center sign-in. Game data can use Game Center saved games
  (`save_game_data()`, `saved_game_loaded`, names in `cloud_paths`). Conflicts
  keep the newest save. Saved games also need the iCloud Documents capability.

`addons/app_store_export` handles the iOS export:

- Forces the Game Center entitlement, iOS 17 (the GodotApplePlugins minimum), and
  the `GodotxRevenueCat` iOS plugin.
- Adds `NSUserTrackingUsageDescription` for the tracking prompt that AdMob's
  consent flow can show. Edit the text in **Project Settings → App Store → iOS**.
- Warns in the export dialog until the iCloud key-value entitlement is in
  **Entitlements → Additional**. `export_presets.cfg` shows the value.

Godot already declares `ITSAppUsesNonExemptEncryption`.

In the Apple Developer portal, enable **Game Center**, **In-App Purchase**, and
**iCloud (Key-value storage)** on the App ID before generating provisioning
profiles. A profile missing a capability fails signing. In App Store Connect,
create the products, achievements, and leaderboards with the same IDs. Declare
PostHog analytics in the App Privacy section and in Godot's **Privacy** export
options, which generate `PrivacyInfo.xcprivacy`.

Data deletion removes the iCloud preferences and the saved games named in
`cloud_paths`. Game Center achievements and scores belong to the player's Apple
Account and cannot be erased by the app.

### Analytics and data deletion

Set your PostHog project API key and ingestion URL in `posthog.json`.
Analytics require opt-in; empty credentials send no events. Child sessions
cannot enable analytics or sign in through the template's account flow.

Connect `AdManager.user_data_deleting` to clear your game's save files and
in-memory state. The template clears its settings and analytics identifier,
retains purchase and age-group flags, and closes the app. It requests deletion
of known cloud snapshots when signed in, without verifying server completion.
Erasing events already stored by an analytics provider requires a separate
provider-side process.

## Licenses

Godot's MIT license asks every game to carry its copyright notice, and most fonts, plugins and
asset packs ask the same. Each notice is a text file in `licenses/`, and every export preset
ships the folder (`include_filter="licenses/*.txt"`). This is the same setup as It Catches Up.

- `GODOT_COPYRIGHT.txt` holds Godot's notice and the licence of every component the engine is
  built from, written from the running engine. Rerun it after each Godot update:
  `godot --headless --path godot-mobile-template --script res://utils/godot_copyright.gd`
- `<Name>-LICENSE.txt` or `<Name>-OFL.txt`: one file per plugin, SDK, font or asset pack.
- Credits has a **Godot Engine license** button that opens godotengine.org/license.
- When you add a font, plugin or asset pack, copy its licence into `licenses/` and add the file
  name to `LICENSE_FILES` in `tests/template_smoke.gd`. The smoke test fails when a listed file is
  missing or empty, when a preset doesn't export the folder, or when `GODOT_COPYRIGHT.txt` came
  from a different Godot build.
- Your game's own licence is `LICENSE` at the repository root. The template's is MIT; replace it.

## Tests

Requires Godot 4.8 and Python 3:

```bash
./run_tests.sh
GODOT_BIN=/path/to/godot ./run_tests.sh
```

The runner finds Godot on PATH or in the standard macOS app location. It imports
a fresh project copy and checks startup, navigation, audio, analytics guards,
store and Game Center logic, and deletion using temporary save data. Existing
saves are left untouched. Installed native addons are checked to load. Without
them, the remaining checks still run.

`tests/core_checks.tscn` covers the parts every template shares: save round trips,
slots, backup recovery, migrations, profile data and language switching. Keep it
identical across templates. Translation gaps are reported before Godot starts.

For additional tests, install gdUnit4 and add suites under `tests/unit/`:

```bash
./run_tests.sh res://tests/unit
```

## CI and releases

GitHub Actions installs the native addons, then runs the template checks on
pushes and pull requests. Deployment is disabled by default.

To enable store releases:

1. Complete [godot-ci's signing and store setup](https://github.com/KyleMcMullin/godot-ci/blob/main/SETUP.md).
2. Generate real export presets and configure the identifiers, Apple team,
   preset names, and project path in `.github/workflows/release.yml.example`.
3. Make the shared `godot-ci` workflow accessible to your repository, add its
   required secrets, and rename the example to `release.yml`.
4. Set repository variables `ENABLE_ANDROID_DEPLOYMENT` and/or
   `ENABLE_IOS_DEPLOYMENT` to `true` for configured platforms.
5. Before enabling iOS, make sure the shared workflow runs
   `python3 scripts/install_addons.py` before it exports. Otherwise the build
   ships without purchases and Game Center.

With releases enabled, pushes to `main` target Play internal/TestFlight;
`v*` tags target Play production/App Store review. Pin the shared workflow's
`uses` ref and `godot-ci-ref` input to the same tested revision for releases.

Keep the marketing version consistent across Project Settings, export presets,
and `version.json`. The shared workflow increments Android build numbers;
iOS build numbers must be set before release. `version.json` does not allocate
build numbers. `.circleci/config.example.yml` is inactive and requires separate
pipeline setup.

## References

[AdMob](https://github.com/poingstudios/godot-admob-plugin) ·
[RevenueCat](https://github.com/godot-x/revenuecat) ·
[Play Games](https://github.com/godot-sdk-integrations/godot-play-game-services) ·
[GodotApplePlugins](https://github.com/migueldeicaza/GodotApplePlugins) ·
[PostHog](https://github.com/dudasaus/godot-posthog-analytics)

Godot splash artwork: [Kenney](https://github.com/KenneyNL/Godot-SplashScreens).
