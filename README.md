# MF935 Companion

A Flutter companion for the **ZTE MF935 MiFi** (MTN Broadband 4G, Airtel NG
and siblings). It replaces the stock `192.168.0.1` web UI with a real app for
Android, Linux and Windows: status, SMS, USSD, data usage, app usage, speed
tests, device controls and alerts.

Everything talks to the MiFi's local goform API. No cloud account, no
telemetry, no browser tab fighting you for the session.

## Features

- **Status** — battery ring, signal, operator, live throughput, online time,
  attached devices, carrier data balance (`*323*4#` on MTN, `*323*1#` on
  Airtel/others, persisted, expiry chips + alerts, raw reply always
  attached). Values left over from a lost session are dimmed and stamped
  with their real age instead of pretending to be live.
- **Data usage** — a full-screen Usage page opened from the Status hero or
  the Info traffic header: one big used number against the alert line, a
  cumulative area chart with 50%/100% gridlines and a labelled forecast, a
  cycle picker, down/up breakdown, and archived months that survive counter
  resets. The alert line is also the low-data notification.
- **App usage** — a Data usage / App usage page. On Android it shows per-app
  mobile + Wi-Fi bytes over 5m–7d or a custom window, with search, a
  hide-system toggle, real icons and foreground screen time (needs the
  system Usage-access grant). On Linux the optional `mf935-netmon`
  collector supplies the same shape; a phone on the same Wi-Fi can read a
  PC's snapshot after Phone access is enabled.
- **SMS** — device/SIM inbox grouped by sender, search, unread filter,
  multi-select + bulk actions, swipe delete, send, centre settings.
- **USSD** — stock-phone display + borderless keypad (`0` long-press =
  `+`), remembered codes, `*…#` normalisation, live menus with tappable
  options and inline Send, multi-step shortcuts (`*312# → 3 → 1` in one
  confirmed tap), and a raw-reply view for when the reply formatter's guess
  looks wrong. PIN prompts are detected from the word “PIN” itself, and
  saved PINs map to the USSD code they belong to: dial that code, the PIN
  fills the reply field, you press send. The runner refuses to type a
  scripted menu option into a PIN prompt.
- **Speed test** — Full M-Lab ndt7 (sustained, most truthful), Quick
  Cloudflare estimate (~10 MB), or Latency-only (12 RTT probes + jitter).
  Every result names its server; a number without a source is not shown.
- **Info** — IMEI/IMSI/firmware/WAN, traffic stats, counter reset.
- **Data path** — router / DNS / HTTPS probes that separate “the MiFi is
  down” from “the MiFi is fine but the internet behind it is dead”.
- **Device** — connected clients with modem-saved names (rename from the
  app; the stock web UI sees the same aliases, `EDIT_HOSTNAME`), power
  management with immediate apply + verified read-backs, reboot/shutdown
  (confirmed).
- **Wi-Fi access** — change the hotspot's name and password from Settings
  (`SET_WIFI_SSID1_SETTINGS`, stock wire shape, Base64 passphrase). Coverage
  uses the firmware's real mode strings (`short_mode` / `standard_mode` /
  `long_mode`); the old numeric values were silently ignored.
- **Resilience** — a session watchdog that re-logs-in after a reboot, a
  persisted activity log, and a filterable connection timeline that feeds
  incident reports.
- **Alerts** — low/full battery, no-signal + recovery, new SMS, inbox nearly
  full, data usage, billing-month rollover, bundle expiry, unreachable modem.
- **Settings** — collapsible sections (connection, appearance, power &
  device, monitoring, reports, advanced) with light/dark/auto theme and an
  accent-colour picker, all persisted.
- **Backup & restore** — the whole usage ledger, plan, alert line, timeline
  and log as one plaintext JSON file or clipboard payload. Import never
  wipes keys the backup omits.

## Quick start

### Android

Join the MiFi Wi-Fi first. Then either install the signed APK from
[Releases](https://github.com/ChromeGenesis/mf935-companion/releases), or:

```sh
flutter pub get
flutter build apk --release
adb install -r -d build/app/outputs/flutter-apk/app-release.apk
```

The default gateway is `192.168.0.1`, the stock password is `admin`. Close
the stock web UI tab: one login session per device, and the browser will
steal it.

### Desktop

```sh
flutter pub get
flutter run -d linux      # or: flutter run -d windows
flutter test              # 212 tests, must stay green
```

## Releases

Current: **v1.1.2** (`1.1.2+14`). The signed APK is attached to the GitHub
release; Linux users build from source with the installer below.

Release checklist:

1. Bump `version:` in `pubspec.yaml`.
2. Run `flutter test`.
3. Run `flutter build apk --release`.
4. Tag `vX.Y.Z`, push the tag, and create a GitHub release with the APK.

## Install (Linux)

```sh
tool/install_linux.sh                    # release build + install + launchers
tool/install_linux.sh --no-build         # reinstall current build (icons/launchers)
tool/install_linux.sh --uninstall        # remove app + PC usage collector
tool/install_linux.sh --uninstall --purge  # also delete collected history
```

Installs to `~/.local/share/mf935-companion/`, adds the app-grid entry and a
Desktop launcher, and registers the icon at every size.

## Optional: share PC app usage

The PC collector is a separate background service because attributing traffic
to processes needs packet access. It uses `nethogs` and writes a read-only
JSON snapshot; the app never runs as root.

```sh
sudo apt install nethogs
sudo tool/setup_pc_usage.sh
```

The collector writes `/var/lib/mf935/pc_usage.json` and serves it on the LAN
for the phone's App usage page. The uninstaller removes the service and its
helper script. Add `--purge` to delete the collected history too. `nethogs`
is a system package and is left alone; remove it with
`sudo apt remove nethogs` if nothing else uses it.

## How login works

The firmware hashes `SHA256(UPPER(SHA256(password)) + LD)` with a per-session
`LD` salt, all uppercase hex (reverse-engineered from the stock
`util.js`/`service.js`, verified live with `{"result":"0"}`).

## Project map

```
lib/
  main.dart               app shell + theme bootstrap (ZteApp)
  core/                   pure Dart: models, transport, decisions (no Flutter)
    zte_client.dart         modem wire protocol (goform GET/POST, cookies)
    zte_utils.dart          codecs, parsers, formatters
    ussd_reply.dart         USSD reply formatter + menu/option parser
    ussd_steps.dart         scripted multi-step USSD shortcut runner
    models.dart             LoginResult / UssdResult / SMS / balance shapes
    poller.dart             background poll loop + latched alerts
    session_recovery.dart   reboot/session-loss policy for the watchdog
    log_store.dart          persisted, rotating activity log + typed events
    conn_timeline.dart      persisted connection timeline (state changes)
    reachability.dart       gateway/DNS/HTTPS probe + fault localisation
    speed_test.dart         M-Lab ndt7 + Cloudflare fallback
    usage_history.dart      monthly usage ledger: samples, rollover archive
    data_plan.dart          plan ledger, forecast and verdict
    app_data_usage.dart     Android per-app usage source
    pc_usage_history.dart   PC collector snapshot parser
    pc_usage_share.dart     LAN sharing constants + discovery
    ui_kit.dart             GlassCard, SectionLabel, StatTile, PillSwitcher…
    theme.dart              dark/light tokens (ZteColors ThemeExtension)
  features/               Flutter widgets, one screen or card per file
    dashboard.dart          shell: session, polling, tabs, recovery watchdog
    status_tab.dart         hero, data path, devices, speed test
    usage_page.dart         Usage: cycle picker, chart, plan, archived months
    app_usage_tab.dart      Data usage / App usage: phone + remote PC
    ussd_tab.dart           dialer, live menus, saved shortcuts
    settings_tab.dart       collapsible sections + theme mode + accent picker
tool/
  install_linux.sh          build + bundle + icons + launchers
  setup_pc_usage.sh         install/remove the mf935-netmon collector
  pc_usage_collector.py     nethogs → per-app JSON
  mf935-netmon.service      systemd unit for the collector
assets/app_icons/           app-icon set for per-app usage rows
test/                       unit + widget tests (212)
```

## Conventions

- Domain logic lives in `lib/core` as pure Dart with unit tests; UI lives in
  `lib/features`.
- Widgets read colours through `context.zc`; persistent data goes through
  `SharedPreferences` keys owned by its domain module.
- Pin secrets stay out of logs and history: PIN prompts are detected from
  the carrier text, and saved PINs are stored only on the device.
- Prefer clear, specific names over clever abstractions. A live session is
  not a log entry.

## Android signing

Android APKs use the committed sideload keystore
(`android/mf935-signing.keystore`, credentials in `android/gradle.properties`)
so `adb install -r` upgrades in place. Release APKs are attached to GitHub
Releases.
