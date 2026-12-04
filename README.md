# MF935 Companion

Desktop companion for the **ZTE MF935 MiFi** (MTN Broadband 4G / Airtel NG and
siblings): auto-login, live status, SMS inbox, USSD dialer, real carrier data
balance, and native alerts — everything the stock `192.168.0.1` web UI does,
without the browser.

## Features

- **Status** — battery ring, signal, operator, live throughput, online time,
  attached devices, carrier data balance (`*323*1#`, Airtel + MTN shapes,
  persisted, expiry chips + alerts, raw reply always attached). Values
  left over from a lost session are dimmed and stamped with their real age
  instead of pretending to be live
- **Data** — full-screen usage page (One UI idiom, opened from the Status
  hero's metric strip and the Info tab's traffic header): one big "used"
  number vs the alert line, a cumulative area chart with 50%/100%
  gridlines, a cycle picker, down/up breakdown, and archived-month
  history that survives every counter reset (rollovers archive, never
  erase); the alert line doubles as the monitor's low-data notification
- **SMS** — device/SIM inbox grouped by sender, search, unread filter,
  multi-select + bulk actions, swipe delete, send, center settings
- **USSD** — stock-phone display + borderless keypad (`0` long-press =
  `+`), remembered codes, `*…#` normalization, live menus with tappable
  options and inline Send, multi-step shortcuts (`*312# → 3 → 1` in one
  confirmed tap), and a raw-reply view for when the reply formatter's
  guess looks wrong. PIN prompts are detected from the word "PIN" itself,
  and saved PINs map to the USSD code they belong to: dial that code, the
  PIN fills the reply field, you press send. The runner refuses to type a
  scripted menu option into a PIN prompt
- **Info** — IMEI/IMSI/firmware/WAN, traffic stats + counter reset
- **Data path** — router / DNS / HTTPS probes that separate "the MiFi is
  down" from "the MiFi is fine but the internet behind it is dead"
- **Device** — connected clients with modem-saved names (rename from the
  app — the stock web UI sees the same aliases; EDIT_HOSTNAME), power
  management with immediate apply + verified read-backs, reboot/shutdown
  (confirmed)
- **WiFi access** — change the hotspot's name and password from Settings
  (SET_WIFI_SSID1_SETTINGS, stock wire shape, Base64 passphrase); Wi-Fi
  coverage uses the firmware's real mode strings (`short_mode` /
  `standard_mode` / `long_mode`) — the old numeric values were silently
  ignored
- **Resilience** — session watchdog that re-logs-in after a reboot, a
  persisted activity log, and a filterable connection timeline that feeds
  incident reports
- **Alerts** — low/full battery, no-signal + recovery, new SMS, inbox nearly
  full, data usage, billing-month rollover, bundle expiry, unreachable modem
- **Settings** — collapsible sections (connection, appearance, power &
  device, monitoring, reports, advanced) with a light/dark/auto theme
  switcher plus an accent color picker, all persisted

## Run

```sh
flutter pub get
flutter run -d windows   # or -d linux
flutter test             # 212 tests, must stay green
```

## Install (Linux)

```sh
tool/install_linux.sh              # release build + install + launchers
tool/install_linux.sh --no-build   # reinstall current build (icons/launchers)
tool/install_linux.sh --uninstall  # remove app + PC usage collector
tool/install_linux.sh --uninstall --purge  # also delete collected history
```

Installs to `~/.local/share/mf935-companion/`, adds the app-grid entry
and a Desktop launcher, and registers the icon at every size — the same
steps, repeatable on any PC.

Per-app PC usage sharing is a separate background service (`mf935-netmon`)
installed with `tool/setup_pc_usage.sh`. The app uninstaller removes the
service and its helper script. Add `--purge` to delete
`/var/lib/mf935/pc_usage.json` too. `nethogs` is a system package and is
left alone; remove it with `sudo apt remove nethogs` if nothing else uses it.

Join the MF935 WiFi first; default gateway `192.168.0.1`, default password
`admin`. One login session per device — close the stock web UI tab so it does
not steal the session.

Android APKs are signed with the committed sideload keystore
(`android/mf935-signing.keystore`, passwords in `android/gradle.properties`)
so CI and local builds are always in-place upgrades.

## Backing up usage history

**Advanced → Backup & restore → Save backup to file** writes the JSON to
the app's own external files directory (pullable with `adb pull`, no root).
**Export** — or the backup icon on the Data usage page — copies the same
plaintext JSON to the clipboard. It includes
the usage ledger (`usage_history_v1`), a one-time immutable snapshot of
the ledger taken on first launch (`usage_history_safety_v1`), the data
plan, alert line, timeline and log. Paste it into a note
or file to keep a copy off-device. Import never wipes keys the backup
omits.

## How login works

The firmware hashes `SHA256(UPPER(SHA256(password)) + LD)` with a per-session
`LD` salt, all uppercase hex (reverse-engineered from the stock
`util.js`/`service.js`, verified live with `{"result":"0"}`).

## Layout

```
lib/
  main.dart             app shell + theme bootstrap (ZteApp)
  core/                 pure Dart: models, transport, decisions (no Flutter)
    zte_client.dart       modem wire protocol (goform GET/POST, cookies)
    zte_utils.dart        codecs, parsers, formatters, USSD reply sanitizer
    ussd_reply.dart       USSD reply formatter + menu/option parser
    models.dart           LoginResult / UssdResult / SMS / balance shapes
    poller.dart           background poll loop + latched alerts
    session_recovery.dart reboot/session-loss policy for the watchdog
    log_store.dart        persisted, rotating activity log + typed events
    conn_timeline.dart    persisted connection timeline (state changes)
    signal_locator.dart   RSRP/RSRQ/SINR sampling + 3GPP band guidance
    reachability.dart     gateway/DNS/HTTPS probe + fault localisation
    speed_test.dart       M-Lab ndt7 runner; speed_history.dart stores runs
    usage_history.dart    monthly usage ledger: samples, rollover archive
    ussd_steps.dart       scripted multi-step USSD shortcut runner
    incident_report.dart  redacted text/JSON evidence bundle
    ui_kit.dart           GlassCard, SectionLabel, StatTile, PillSwitcher…
    theme.dart            dark/light tokens (ZteColors ThemeExtension)
  features/             Flutter widgets, one screen or card per file
    dashboard.dart         shell: session, polling, tabs, recovery watchdog
    status_tab.dart        hero, data path, devices, speed test
    ussd_tab.dart          dialer, live menus, saved shortcuts
    usage_page.dart        usage page: cycle picker, cumulative chart,
                           down/up breakdown, archived months
    settings_tab.dart      collapsible sections + theme mode + accent picker
    internet_check_card.dart  data-path probe card
    timeline_card.dart     filterable connection timeline
```

Conventions: domain logic lives in `lib/core` as pure Dart with unit tests,
UI lives in `lib/features`, widgets read colours through `context.zc`, and
persistent data goes through `SharedPreferences` keys owned by its domain
module.
