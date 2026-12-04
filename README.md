# Advanced Charging Controller (ACC)

Before you install: ACC changes how your phone charges, so use it at your own risk.
Read the Disclaimer at the end (section 12) first.

ACC stops your phone from charging past a level you pick, such as 75%. It starts charging again at a lower level, such as 70%. Batteries last longer when they are not kept full.

ACC is a module for rooted phones. It runs on Magisk, KernelSU and APatch, and on other root tools such as SuperSU, with extra steps (section 11). The "Words used in this guide" list explains unfamiliar words.

This fork is maintained by [Seyed Ehsan Hadi](https://github.com/seyedehsanhadi). The defaults already work, so you can install it and change nothing.

Contents:

- [Quick start](#quick-start)
- [Words used in this guide](#words-used-in-this-guide)
- [1. What ACC does](#1-what-acc-does)
- [2. Requirements](#2-requirements)
- [3. Install](#3-install)
- [4. AccA app](#4-acca-app)
- [5. Everyday commands](#5-everyday-commands)
- [6. Settings](#6-settings)
- [7. Charging switches](#7-charging-switches)
- [8. Troubleshooting and FAQ](#8-troubleshooting-and-faq)
- [9. Updating](#9-updating)
- [10. Uninstall](#10-uninstall)
- [11. Advanced](#11-advanced)
- [12. Links, credits and license](#12-links-credits-and-license)

## Quick start

Use these steps to install ACC and set your first levels.

1. Download the ACC zip from the [releases page](https://github.com/seyedehsanhadi/acc/releases).
2. Open your root manager (Magisk, KernelSU or APatch), go to Modules, tap Install from storage, and pick the zip. Reboot if the root manager asks.
3. ACC starts by itself and keeps charging between 70% and 75%. To check, open a terminal app such as Termux. Type `su`, which gives it root rights, and tap Grant when asked. Then run `acc -D`. ACC works if it prints "accd <version> (<code>) is running (PID <n>)". If it prints "accd is not running", reboot once. Or install AccA (step 5) and skip the terminal.
4. To change the levels, run `acc 80 75` in the same terminal. The first number is where charging stops. The second is where it starts again.
5. Optional: install the [AccA app](https://github.com/seyedehsanhadi/AccA/releases) to use buttons instead of commands. AccA does not contain ACC, so flash the zip first.

You do not have to understand every setting. Start with the defaults. If something goes wrong, see section 8.

## Words used in this guide

These are the plain meanings of the technical words in this guide.

- root: full control over your phone, which normal apps do not have. Only a rooted phone can run ACC.
- root manager: the app that gives other apps root and installs modules (add-ons). Magisk, KernelSU and APatch are root managers. ACC is a module.
- terminal / Termux: an app where you type commands instead of tapping buttons. Termux is a free one.
- root shell (`su`): a terminal with root rights. You open one by typing `su` and pressing Enter.
- daemon: the part of ACC that keeps running in the background and watches the battery.
- charging switch: the setting ACC flips to turn charging off and on.
- control file: a small system file that ACC writes to control charging, for example to turn it off or limit the current. A charging switch is one.
- idle mode: the phone runs from the charger while the battery is left alone. The charging current reads close to 0 (10 mA or less).
- wakelock: a request that keeps the phone awake.
- cooldown cycle: short charging pauses that reduce battery stress from high temperature or high charging voltage.
- mA / mV: milliamps and millivolts, the units for charging current and voltage.
- config file: the text file where ACC saves your settings.
- log: a text file where ACC writes what it did.
- flash (a zip): install it through your root manager.
- AMPS: Adaptive Multi-device Probe & Selector, the tool that tests the charging switches on your phone.
- AccA: the free companion app that gives ACC buttons instead of commands.

## 1. What ACC does

What ACC does, and what this fork adds.

ACC watches the battery level. It turns charging off at the high level you chose and back on at the low one. Lithium batteries wear out faster when they sit full or nearly empty for long periods. Keeping them in the middle range helps. Background reading: [Battery University, BU-808](https://batteryuniversity.com/article/bu-808-how-to-prolong-lithium-based-batteries).

To do this, ACC writes to small system files that control the part of the phone that charges the battery.

### What this fork adds to the original ACC

- Find my charging switch (`acc -ss f`, or a button in AccA): tests the switches on your phone live and suggests one that really holds your limit. You then lock it with one tap or one command.
- Self-healing switch choice: if a switch ACC picked stops holding your limit, ACC drops it and picks another.
- Crash protection: control files that crashed the phone during a scan are never written again, unless you allow one with `acc -sb rm <file>`.
- One-tap diagnostics (`acc --diag`): one bundle with everything needed to find a problem, with serial numbers, IMEI and similar IDs removed.
- Safer settings: wrong values such as `acc 999` are refused instead of silently changed.
- Fast-charge friendly: a fast-charge guard, a charger re-kick (ACC makes the charger renegotiate fast charging) and an early boot cap (a limit that works before Android has started). See section 11.
- Rollback: to the previous version with `acc -b`, and an uninstall that keeps your downloaded zips.
- Many bug fixes from the original, listed in `changelog.md`.

## 2. Requirements

What your phone needs first.

- A rooted Android phone. KaiOS, a different phone system, is also supported.
- A root manager such as KernelSU, Magisk or APatch.
- A terminal app such as Termux. Every ACC command needs root, so type `su` first. Without it you usually see `acc: not found` or a permission error.
- Busybox (a bundle of basic tools). Magisk, KernelSU and APatch already include it. Ignore this unless the install fails with "ERROR: a usable busybox/toybox could not be found or installed." See section 11.

## 3. Install

Install on Magisk, KernelSU or APatch.

1. Flash the ACC zip as shown in the quick start.
2. Reboot if your root manager asks. Then open Termux, type `su` and tap Grant when asked.
3. Run `acc -D`. ACC works if it prints "accd <version> (<code>) is running (PID <n>)". If it prints "accd is not running", reboot once. ACC starts when Android has finished booting, sometimes a minute later.
4. Optional: install the AccA app (section 4).

On SuperSU or another root tool, see section 11.

## 4. AccA app

AccA lets you control ACC with buttons.

It has settings for the stop and start levels, current and voltage limits and other common options. It also has a "Find my charging switch" button (section 7) and a diagnostics button, which does the same as `acc --diag` (section 11).

## 5. Everyday commands

The commands you will use most.

Run them in a root shell. After `-d` and `-e` you can add a battery percent such as `70%`, or a time such as `1h` (hours), `30m` (minutes) or `60s` (seconds). Other commands are in section 11.

| Command | What it does |
|---|---|
| `acc` | Opens the setup wizard. |
| `acc 80 75` | Stops charging at 80% and starts again at 75%. |
| `acc -i` | Shows battery info. Add a word to filter, for example `acc -i volt`. |
| `acc -d` | Stops charging with no end. The daemon stays stopped until you run `acc -e` (or `accd`). |
| `acc -d 70%`, `acc -d 1h` | Pauses charging until the battery falls to 70%, or for 1 hour. |
| `acc -e 75%`, `acc -e 30m` | Charges until the battery reaches 75%, or for 30 minutes. A plain number such as `acc -e 75` means percent. Millivolts work too, for example `acc -e 4100mv`. With a level or a time, `acc -d` and `acc -e` wait until it is reached and then leave the ACC daemon stopped: run `accd` afterwards. A plain `acc -e` restarts the daemon itself. |
| `acc -f 95` | Charges once to 95%, ignoring your limits. Without a number, charges to 100%. |
| `acc -f 0` | Cancels a one-time charge and returns to your limits. |
| `accd` | Starts or restarts the daemon (same as `acc -D start`). |
| `accd.` | Stops the daemon (same as `acc -D stop`). |
| `acc -D` | Shows the daemon status. `acc -D start`, `acc -D restart` and `acc -D stop` control it. |
| `acc -sp` | Prints your settings. |
| `acc -t` | Tests the known charging switches. |
| `acc -ss f` | Runs "Find my charging switch". |
| `acc --diag` | Collects a bundle of diagnostic files for the developer. |
| `acc -le` | Exports all logs to `/sdcard/Download/acc-logs-<device>_<date>.tgz` (one compressed file). If the copy to /sdcard fails, ACC prints the path `/data/adb/vr25/acc-data/logs/acc-logs-<device>.tgz` instead. |
| `acc -U` | Removes ACC, after asking you to confirm. |

## 6. Settings

Settings change how ACC behaves. The defaults suit most people.

Set values with `acc -s name=value`. You can set several at once: `acc -s pause_capacity=60 resume_capacity=55`. Most settings have a short alias, so `acc -s pc=60 rc=55` and `acc 60 55` do the same. ACC saves your settings in the config file (section 11). If a value is not allowed, `acc -s` says why and saves nothing. On/off settings take `true` or `false`. `prioritize_batt_idle_mode` also takes `no`, and `warnings` takes `on` or `off`.

### Battery levels

| Setting | Alias | Default | What it does |
|---|---|---|---|
| `pause_capacity` | `pc` | 75 | Charging stops at this percent. |
| `resume_capacity` | `rc` | 70 | Charging starts again at this percent. |
| `shutdown_capacity` | `sc` | 5 | ACC shuts the phone down at this percent, but only while it is not charging and has been on for 15 minutes or more. It warns when the battery is 5% above this level, and shuts down only once each time the battery drops this low. A value below 1 turns it off. It must stay below `resume_capacity`; otherwise ACC lowers it to `resume_capacity` minus 1. |
| `cooldown_capacity` | `cc` | 101 | The level where the cooldown cycle starts. 101 means off. Cooldown only runs if you also set `cooldown_current`, or `cooldown_charge` and `cooldown_pause` (below). |
| `off_mid` | `om` | true | Keeps charging off after a reboot or daemon restart if the battery is between your two levels. Also after you unplug and plug in again once ACC has stopped at `pause_capacity`: charging waits for `resume_capacity`. Set it to false to charge on every plug-in. |

Example: with 75 and 70, charging stops at 75% and starts again once the battery falls to 70%.

Levels are percent (0 to 100), or millivolts (3001 to 5000) if you prefer voltage. `acc 75 70` refuses a value out of range. `acc -s` refuses it too, and changes nothing. ACC always keeps the start level below the stop level.

### Current and voltage

| Setting | Alias | Default | What it does |
|---|---|---|---|
| `max_charging_current` | `mcc` | not set | Limits charging current in mA (0 to 9999). `acc -s` refuses a higher value. Not every phone accepts every value. |
| `max_charging_voltage` | `mcv` | not set | Limits charging voltage in mV (3700 to 4300; a value outside is moved to the nearest end). Very few phones support it. |
| `current_workaround` | `cw` | false | Turn on only if current limits do nothing. It uses only current control files with "batt" in the path. |

Shortcuts: `acc -s c 500` limits current to 500 mA, and `acc -s c -` removes the limit. `acc -s v 3900` limits voltage to 3900 mV, and `acc -s v -` removes the limit.

Current limits work on most phones. Voltage limits are rare, and on some phones they make the battery percent drift.
### Temperature

All values are in degrees Celsius. The default is `temperature=(45 50 40 55)`, in this order: cooldown, max, resume, shutdown. `max_temp` must be 20 to 60 and `shutdown_temp` 40 to 70. `acc -s` refuses other values, and any temperature that is not a whole number. For `cooldown_temp` and `resume_temp`, ACC adjusts the value instead and prints a note: `resume_temp` stays at 15 or more and below `max_temp`, and `cooldown_temp` stays below `max_temp`. If `cooldown_temp` ends up less than 3 degrees below `max_temp`, ACC sets `cooldown_temp` to `max_temp` minus 5 and `resume_temp` to `max_temp` minus 10 (not below 15).

| Setting | Alias | Default | What it does |
|---|---|---|---|
| `cooldown_temp` | `ct` | 45 | At or above this, ACC starts the cooldown cycle. |
| `max_temp` | `mt` | 50 | At this, charging pauses. |
| `resume_temp` | `rt` | 40 | After a heat pause, charging resumes at this. |
| `shutdown_temp` | `st` | 55 | At this, the phone shuts down to protect the battery. Allowed range 40 to 70. Raising `max_temp` above 55 moves it to `max_temp` plus 5, but only if it is still 55 and you did not set `shutdown_temp` in the same command. |

Example: with the defaults, charging pauses at 50 degrees and resumes at 40.

The cooldown cycle starts from `cooldown_capacity` or `cooldown_temp`. It does nothing until you set `cooldown_current`, or both `cooldown_charge` and `cooldown_pause`. Use `cooldown_charge` (`cch`) and `cooldown_pause` (`cp`), in seconds, for example `acc -s cch=50 cp=10`. Or set `cooldown_current` (`cdc`), a lower current in mA, or a percent of the maximum such as `50%`, used during cooldown.

### Charging switch

| Setting | Alias | Default | What it does |
|---|---|---|---|
| `charging_switch` | `s` | automatic | The charging switch ACC uses (section 7). |
| `force_off` | `fo` | false | Last resort, if the system keeps turning charging back on. |

### Idle mode and apps

| Setting | Alias | Default | What it does |
|---|---|---|---|
| `allow_idle_above_pcap` | `aiapc` | false | Allows idle mode above the stop level. With false, ACC avoids idle mode above the stop level. Keep it off if the phone stays plugged in for days, so the battery is not held high. |
| `prioritize_batt_idle_mode` | `pbim` | true | Prefers a switch that gives idle mode. `no` prefers the opposite. Used only while ACC picks the switch itself: it first tries switches known to give idle mode and waits up to 60 seconds on each. |
| `idle_apps` | `ia` | empty | App IDs or parts of them (for example `maps` matches `com.google.android.apps.maps`), separated by commas or spaces. While one of them is open, ACC uses idle mode. Example: `acc -s ia=maps,codm,pokemon`. |

### Resets, reboots and other

| Setting | Alias | Default | What it does |
|---|---|---|---|
| `reboot_resume` | `rr` | false | Reboots the phone to turn charging back on when the charger is plugged in and the battery is at or below `resume_capacity`. ACC posts a notification 60 seconds before, so you can cancel it. If repeated reboots do not help, ACC stops rebooting and writes a warning to the log. Run `accd.` to abort. It reboots at most 2 times in a row, and only when the battery temperature is below `max_temp`. |
| `warnings` | | off | `on` shows ACC's warnings as notifications. With `off`, they only go to `/data/adb/vr25/acc-data/warnings.log`. |
| `reset_batt_stats_on_pause`, `_on_plug`, `_on_unplug` | `rbsp`, `rbspl`, `rbsu` | false | Reset battery stats when charging pauses, when you plug in, or when you unplug. |
| `run_cmd_on_pause` | `rcp` | empty | Runs a command after charging pauses. |
| `batt_status_workaround` | `bsw` | true | Treats the battery as not charging when Android says "Charging" but the current is 40 mA or less. Turn it off if your phone reports wrong current values. |
| `lang` | `l` | en | Display language. The translations are poor or out of date. |
| `apply_on_boot` | `ab` | empty | Writes values to control files on boot and when the daemon starts or restarts. Each entry is `file::value::default`, for example `acc -s ab=wireless/voltage_max::9000000`. The default is put back when the daemon stops. Add `--exit` at the end to make the daemon stop after it applies the settings. |
| `apply_on_plug` | `ap` | empty | Same entry form as `apply_on_boot`, but ACC applies it again and again while the phone is charging. It has no `--exit`. |
| `ui_refresh` | `ur` | 0 | Seconds between the daemon's idle updates of the data AccA shows. 0 updates only when the level or status changes. Other values below 5 become 5. It never changes what ACC does to the battery. |
| `capacity_mask` | `cm` | false | Makes Android use a scale where `shutdown_capacity` is the bottom and `pause_capacity` is 100%, so the level never looks capped. Android never sees less than 2%. Works only when `pause_capacity` is 100 or less. |
| `temp_level` | `tl` | 0 | A second way to limit current, as a percent (0 to 100), for phones with "temperature level" or `siop_level` files. At the top level, charging current is blocked. Try `tl=1` if `max_charging_current` is ignored when the phone is hot. |
| `amp_factor`, `volt_factor` | `af`, `vf` | not set | Unit multipliers (usually 1000000 or 1000). Only set these if `acc -i` shows wrong units. |
| `input_amp_factor`, `temp_factor` | | not set | Unit multipliers for input current (1000 or 1000000) and temperature (1, 10 or 1000). Only set these if `acc -i` shows wrong units. |
| `batt_status_override` | `bso` | not set | Forces the battery status to `Idle` or `Discharging` while the charging switch is off. Works only with a switch you set by hand with `acc -ss`. |

## 7. Charging switches

How ACC turns charging off, and what to do if it cannot.

A charging switch is a control file that turns charging on and off. You do not have to pick one. In automatic mode, ACC tries the known switches and uses the first one that stops charging. If a switch ACC picked by itself stops holding your limit 3 times in a row, ACC drops it, writes a warning, and picks another. If no switch can stop charging, ACC keeps running and keeps trying, and the log says so. ACC never replaces a switch you locked yourself. It writes a warning to the log instead.

### Find my charging switch

This tool (AMPS) tests each switch on your phone and suggests one that works. It puts back every value it changed when it finishes, and reports any it could not. In AccA, tap "Find my charging switch", then "Apply this switch" to use the result. In a terminal, run `acc -ss f`; it ends by printing the `acc -s charging_switch=...` line to run. Keep the phone plugged in, unless the scan asks you to unplug. Each scan in the app has a matching terminal command:

| Scan | In AccA | In a terminal | Time |
|---|---|---|---|
| Quick | "Quick scan" | `acc -ss f` (same as `acc -ss f --quick`) | about 2 to 5 minutes |
| Deep | "Deep scan", then "Standard" | `acc -ss f --deep` | about 5 to 15 minutes |
| Highest accuracy | "Deep scan", then "Highest accuracy" | `acc -ss f --deep --unplug` | about 10 to 20 minutes, and it asks you to unplug |

`acc -ss f --unknown` also searches control files that no list knows about, and is the slowest. `acc -ss f --help` lists the options.

### Choosing a switch by hand

Do this when automatic mode is not reliable.

1. Run `acc -t` to see which switches work. `acc -t p` also tests switches found in the power supply log.
2. Run `acc -ss` and pick a working switch. `acc -ss::` lists the working ones, and `acc -ss 2` picks number 2 from that list.
3. Check that the switch works well over a few days. If not, try another.

A switch you set by hand turns off automatic mode. If it stops working, ACC keeps it and writes a warning to the log. Pick another with `acc -ss`. To block or set switches directly, see section 11.

## 8. Troubleshooting and FAQ

Fixes for common problems.

| Problem | What to do |
|---|---|
| `acc: not found` or permission denied | Type `su` first. If it still fails, reboot, or flash the zip again. |
| Charging does not stop | Run `acc -ss f` to find a switch. It only suggests one; it does not apply it. |
| Reboot loop (the phone restarts again and again) | See "Reboot loop" below. |

### Unable to charge

On some Xiaomi phones, such as the Poco X3 Pro, ACC can trigger the power chip into blocking charging. Do not let the battery drain very low. For a fix to try, see "Rare problems" in section 11. If charging never comes back, ask on Telegram (section 12).

### Reboot loop

At boot, ACC waits until Android has finished starting (up to 3 minutes). If it had to wait, it waits 1 more minute. If the phone keeps rebooting, open your root manager, turn the ACC module off and reboot. Then uninstall ACC. If the phone cannot boot far enough to open the root manager, flash `acc_flashable_uninstaller.zip` (attached to each release) in recovery. It restores charging and removes ACC. If it says ACC files are still present, /data is encrypted: decrypt it in recovery (enter your PIN or pattern) and flash again. To stop the daemon by hand, see "Boot loops and logs" in section 11. `acc -t` saves its results to a log and skips switches that crashed the phone before.

### Charging stops and does not resume, or goes past the limit

Android can turn charging back on seconds after ACC turns it off, and the battery then reaches 100%. Fix this with a switch that works (section 7); use `force_off` (a switch setting that forces charging off) only as a last resort. If a wakelock (something that keeps the phone awake) appears when charging stops, pick a switch that does not cause one. Setting the start level one below the stop level can help, for example `acc 75 74`.

### Why the daemon stopped

Run `acc -l tail` to see the last lines of the log and the reason. When `acc` exits with 7 or 10, or the daemon exits with 1, 2, 7 or 127, ACC saves the logs to `/sdcard/Download/acc-logs-<device>_<date>.tgz`, or to `/data/adb/vr25/acc-data/logs/` if that copy fails. If no switch can stop charging, run Find my charging switch (section 7).

### Does ACC work when Android is off?

Usually not. ACC needs Android running. It works in some recovery menus. See "Rare problems" in section 11.

### What is idle mode?

Idle mode suits long use while plugged in, such as navigation, games or a server. The battery still discharges very slowly. If the phone stays plugged in for long periods, keep the charge between 40% and 60%.

### Unexpected reboots

Wrong control files can cause reboots. ACC blocks them (see `acc -sb` in section 11) and logs them in `write.log`. ACC can block a control file by mistake. If a switch stopped working, send that file to the developer.

### One-time full charge

`acc -f` charges once to 100%, or to the number you give, with no limits. Use it before a long day away from a charger. It ends when the battery reaches that level, when you reboot, or when the daemon restarts, which changing a setting does. `acc -f 0` cancels it early.

### Reporting an issue

Open an issue on GitHub or ask on Telegram (links in section 12). Run `acc -le` right after the problem happens. It prints the path of the .tgz, normally /sdcard/Download/acc-logs-<device>_<date>.tgz. Attach that file.

## 9. Updating

Get a new version, or go back to an old one.

- From your root manager, use the module's Update button. Magisk's Update button reads the module's update info. If your root manager shows no Update button, download the zip from Releases and flash it.
- Or flash the release zip with `acc -F <zip>`.
- `acc -u` (or `acc --upgrade`) downloads nothing. It only prints these two options and the releases link, then exits with code 1.
- You do not need to uninstall first.
- To go back, run `acc -b`. It needs a backup made by a previous update. Without one it prints that nothing changed and exits 1. Add `n` (`acc -b n`) to keep your current settings. Add `v` (`acc -b v`) to only print the version code it would restore.

## 10. Uninstall

Remove ACC.

Run `acc -U` and type `yes` to confirm (`acc -U a` skips the question, for example in a script or on a phone with no console). ACC first restores normal charging and the battery level display, then deletes the module, your settings and its logs, its boot scripts, and its copy inside AccA. Logs you exported to /sdcard/Download are kept. AccA stays installed; uninstall it like any app. No reboot is needed.

## 11. Advanced

Most people never need this part. It covers other root tools, extra commands and low level tools. The kernel is the core of Android, which talks to the phone's hardware.

### Other root tools (SuperSU, an older root manager, and others)

Use this to run ACC on a root tool that does not start it at boot.

Magisk, KernelSU and APatch start ACC at every boot. Other tools do not, so you need a tarball install (one compressed file that holds many files) and a boot hook (a small script that starts ACC when the phone turns on).

1. Put `install-tarball.sh` and the ACC archive in one folder, then run `sh install-tarball.sh` as root. Get the archive from GitHub, for example https://github.com/seyedehsanhadi/acc/archive/dev.tar.gz, and save it as `acc-dev.tar.gz`. The file name must start with `acc-` or `acc_`, and the folder inside must have the same name without `.tar.gz`. A file named plain `dev.tar.gz` is not found.
2. Install Termux:Boot, a Termux add-on that runs scripts at startup, from the same source as Termux (both from F-Droid, an app store, or both from GitHub) and open it once. Then, in a normal Termux prompt (do not type `su` first), run:

```
mkdir -p ~/.termux/boot
printf '%s\n' '#!/data/data/com.termux/files/usr/bin/sh' 'su -c "test -f /dev/.vr25/acc/acca || sh /data/adb/vr25/acc/service.sh"' > ~/.termux/boot/start-acc
chmod 700 ~/.termux/boot/start-acc
```

Grant Termux permanent root when asked. Anything else that can run a root command at boot (init.d or su.d scripts, which run at startup, or the Tasker or MacroDroid automation apps) can run the same `su -c` line instead.

3. Reboot, wait a minute, then run `acc -D` from a root shell. It should say "is running".

`acc -U` does not remove `~/.termux/boot/start-acc`; delete it yourself.

Until `acc` works as a command, run it as `sh /data/adb/vr25/acc/acc.sh`.

### More commands

Use these for less common jobs.

| Command | What it does |
|---|---|
| `acc -f 90 -a` | Charges once to 90%, and your limits apply again as soon as you unplug. If the phone cannot detect the unplug, end it with `acc -f 0`. |
| `acc -D start`, `acc -D restart`, `acc -D stop` | Starts, restarts or stops the daemon. When it stops, charging is turned back on, unless the battery is at or above your stop level or too hot. Then it stays paused until you unplug and replug. |
| `acc -c` | Opens the config file in an editor. |
| `acc -sr` | Restores the default settings. `acc -sr a` also deletes the logs that record blocked control files (`write.log` and `ps-blacklist.log`). |
| `acc -l` | Shows the daemon log. `acc -l -a` shows the ACC log. |
| `acc -T` | Shows the daemon log live, as it is written. |
| `acc -ss` | Lets you pick a charging switch. |
| `acc -b` | Goes back to the previous ACC version (section 9). |
| `acc -F` | Flashes a zip. With no zip, opens a file picker. |
| `acc -u` | Prints how to update (it no longer updates by itself). |
| `acc -v` | Prints the ACC version and version code. |
| `acc -H <mAh>` | Prints an estimated battery health from the design capacity you give. |
| `acc -w` | Shows live battery readings until you press Ctrl+C. |
| `acc -R` | Resets battery stats. |
| `acc --diag-verbose on 6` | Makes the next `acc --diag` include a live sample, for a rare bug. Turns itself off after the hours you give (default 24). |

### Fast-charge and boot commands

Use these to tune ACC on phones with fast charging.

VOOC, SuperVOOC and HyperCharge are brand names for fast charging.

| Command | What it does |
|---|---|
| `acc --fcguard [on\|off]` | Fast-charge guard, on by default. While fast charging (VOOC, SuperVOOC, HyperCharge and similar) is active, ACC skips cooldown pauses, because they end the fast charge until you replug. Turn it off to always run cooldown. |
| `acc --early-cap [on\|off]` | Caps overcharge in the short gap before Android starts. It turns itself off after three boots in a row that do not finish, or after one boot where the early cap did not finish. Run it with no value to see the state. |
| `acc --cdthr-preset [on\|off\|reset]` | Off by default. On a worn battery where fast charging ends early, ACC learns the voltage where it ended and avoids cooldown steps past it. `reset` forgets what it learned. Without a value it prints the state. |
| `acc -sk [on\|off]` | Charger re-kick. When charging looks stuck, ACC makes the phone detect the charger again. Turn it off if it disturbs fast charging. |

### Config file and backups

Use this to find your settings file and save a copy.

The config file is `/data/adb/vr25/acc-data/config.txt`. Edit it with `acc -c` or any root text editor.

- `acc -E /sdcard/Download/acc-backup.txt` saves your settings to a file.
- `acc -s /sdcard/Download/acc-backup.txt` loads them back. This merges over your current settings, so run `acc -sr` first for a clean restore.

### Charging switch tools

Use these to set, block or add charging switches by hand.

- You can set a switch directly: `acc -s s="battery/charging_enabled 1 0 --"`. The ` --` at the end turns off the automatic search.
- `acc -sb` lists control files that crashed the phone during a scan. ACC never writes to them again. `acc -sb rm <file>` allows one again, and `acc -sb clear` allows all. `acc -sb add <file>` blocks one yourself.
- To change which control files ACC tries, copy `ctrl-files.sh` from `/data/adb/vr25/acc/` to `/data/adb/vr25/acc-data/plugins/`, edit the copy, then run `acc -D restart`.

### Diagnostic bundle

Use this to collect the files a developer needs to find a problem.

`acc --diag` collects one bundle for the developer. It covers charging, reboots and root. It holds your device name, your settings, the live charge state, ACC's logs, and Android's crash and reboot records. Serial numbers, IMEI, IMSI, ICCID, MEID and Android ID in property dumps, and MAC and email addresses anywhere in the bundle's text, log and JSON files, are replaced with placeholders such as `[REDACTED]`, `[MAC]` or `[EMAIL]`.

- `acc --diag --core` is small and the default.
- `acc --diag --full` adds everything.
- `acc --diag --sample` adds a 20-second live reading. `acc --diag --sample=60` reads for 60 seconds (5 to 300, default 20).

The bundle goes to `/data/local/tmp`, or to `/sdcard/Download` if that is writable.

### Boot loops and logs

Use this if the phone reboots again and again, or to find ACC's logs.

During a boot loop you have time to run `pkill -9 -f accd` (force-stops the daemon; only if you know what you are doing), or `accd -x` to save logs to `/sdcard/Download/accd-<device>.log`.

- Logs that vanish at reboot: `/dev/.vr25/acc/`.
- Logs that stay: `/data/adb/vr25/acc-data/logs/`.
- `/data/adb/vr25/acc-data/logs/write.log` lists control files ACC wrote to. A line that starts with `#` is a file ACC blocked.

### Rare problems

Use this for problems that need a startup menu, recovery or busybox.

- A Xiaomi power chip that blocks charging: a community report suggests rebooting into the bootloader or fastboot and back to Android. Fastboot and bootloader are a startup menu you reach by holding a button combination while the phone starts.
- ACC does not work when Android is off. It works in some recovery menus. Recovery is a special menu you open with the phone switched off, used to install zips. If you do not want to flash the zip again, start ACC by hand there with `sh /data/adb/vr25/acc/service.sh`.
- If `acc` says busybox is missing, put a busybox file in `/data/adb/vr25/bin/`. Busybox is a small bundle of basic command line tools.

### Exit codes

For scripts and developers. When a command fails, it returns one of these numbers.

<details><summary>Exit codes</summary>

| Code | Meaning |
|---|---|
| 0 | Success. |
| 1 | General failure. |
| 2 | Wrong command syntax. |
| 3 | Busybox is missing, or a required part or value is missing or wrong. |
| 4 | Not running as root (installer). |
| 5, 6 | Not used by ACC. Only the separate installer scripts (`install-online.sh`, `install-tarball.sh`) still return them. |
| 7 | Failed to stop charging. In `install-online.sh`, it means the update download or extract failed. |
| 8 | Daemon already running. In `install-online.sh`, it means the update installer failed. |
| 9 | Daemon not running. |
| 10 | No charging switch works (`acc -t`). |
| 11 | Current out of the 0 to 9999 mA range. |
| 12 | Start-up failed. |
| 13 | Could not lock `/dev/.vr25/acc/acc.lock` (a file that stops two ACC copies running together). |
| 14 | ACC will not start, because a "disable" flag is set. |
| 15 | A charging switch works, and the battery reports Idle (`acc -t`). |
| 16 | Not used anymore. |

</details>

## 12. Links, credits and license

### Links

- [Telegram Group](https://t.me/+hU1oF-BCf5hmM2Rk)
- [Buy me a coffee](https://buymeacoffee.com/seyedehsanhadi)
- [Ko-fi](https://ko-fi.com/seyedehsanhadi)
- [Fork Repository](https://github.com/seyedehsanhadi/acc)
- [AccA App](https://github.com/seyedehsanhadi/AccA)
- [Battery University, BU-808: How to prolong lithium ion batteries lifespan](https://batteryuniversity.com/article/bu-808-how-to-prolong-lithium-based-batteries)
- [Upstream Repository: VR-25/acc, original ACC by VR-25 (GPLv3)](https://github.com/VR-25/acc)

### License

Copyright 2017-2024, VR25 (original ACC)
Copyright 2026, Seyed Ehsan Hadi (fork changes and AMPS)

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.

### Disclaimer

Always read/reread this reference prior to installing/upgrading this software.

ACC manipulates Android low level (kernel) parameters which control the charging circuitry. The author assumes no responsibility under anything that might break due to the use/misuse of this software. By choosing to use/misuse it, you agree to do so at your own risk.

To prevent fraud, do NOT mirror any link associated with this project.
Do NOT share builds (tarballs/zips)! Share official links instead.
