# AMPS - Adaptive Multi-device Probe & Selector

Charge-switch finder shipped inside ACC (`acc-compat.sh`, identical to `amps.sh`) and bundled in AccA as "Find my switch". Its version line is its own; it does not follow ACC's or AccA's.

## v7.3.16

Fixed
- A switch that ends the charger link is no longer reported as the user unplugging. On an LG V60 on a Qi pad, writing `wireless/charging_enabled=0` made the receiver stop the power transfer; AMPS waited 30 s, said "charger unplugged mid-run" and skipped every remaining live test. AMPS now asks to put the phone back on the pad (or replug), waits up to 60 s, and when the charger returns it marks that switch unusable, lists it on `LINKDROP=` and continues. A charger that does not return blames no switch. Group writes are attributed the same way.
- `IDLE_MODE=unknown` instead of `no` when live tests were cut short and no bypass was found.
- The "tested N" lines count the tests that ran, not the candidates.
- DOUBLE-CONFIRMED matches the whole switch path. `dc/input_suspend` was confirmed by ACC's history entry for `wireless/input_suspend`.

## v7.3.15

Fixed
- A native %-limit that holds by draining the battery is no longer treated as a finished answer. 7.3.12 kept it out of RECOMMENDED, but the verdict still headlined it as "YES (BEST) ... the battery holds flat", and a Quick scan took it as proven and skipped the new trusted switches (6b) and the discovery layers. Seen on a moto g86 5G (MT6878), where `qpnp upper_limit` drained 215 mA and the verified cut was the real pick. The verdict now names a draining limit as PARTIAL, and the Quick search goes on as it does for a phone with only a cut or a draining switch. A limit that holds flat is handled as before.
- A saved control the firmware changed on its own is no longer written back or reported as unresolved. On an Xperia XZ1 Compact (msm8998) `usb/current_max` refused every AMPS write, then AICL moved it from 1150000 to 1125000; the restore wrote the stale value over the firmware's three times and called the run incomplete. A node AMPS never changed, whose current value is none of the values AMPS tried, is now left as the firmware set it and named in a note. A write that reported failure but landed is still restored.
- The SUPER fallback no longer writes `*activat*` nodes. Sony's `battery/smart_charging_activation` turns on with 1 and refuses 0 until a reboot, so the scan left it changed.

## v7.3.14

Fixed
- A phone that restarts while AMPS is only reading its charger folders no longer gets a working switch blacklisted. On a moto g86 5G (MT6878) every scan restarted the phone in LAYER S2, which only reads. The gate before it had just rewritten `current_cmd` to `0 0` and `en_power_path` to `1`, both already at those values. The journal of that finished write was deleted without a sync, the restart brought it back, and the next scan blamed it. Blocking it moved the blame to the other node, ACC then dropped `current_cmd`, its own working switch, and the next scan restarted the phone again.
- Node snapshots now record which folder they are reading, one sync per folder. A restart during a read puts that folder on a per-phone list of folders the snapshots leave out, blames no write and names the folder. Snapshots taken while a switch under test is engaged keep blaming that switch. `--blacklist` lists the folders, `--blacklist rm read:<folder>` allows one again, and `--blacklist clear` clears them.
- Removing a switch from the blocked list, or clearing the list, also clears ACC's one-time release marker for it. A stale marker meant that if the same switch was blocked again in auto mode, ACC skipped releasing it.

## v7.3.13

Fixed
- A Highest-accuracy scan could end with "No reliable switch found" after it had verified working switches. On a Xiaomi duchamp (MT6897) each node snapshot took about 125 seconds; LAYER 6e started 87 seconds before the deadline, needs two snapshots, and the safety timer stopped the scan at the deadline plus 120 seconds, before the report. Three held switches (`battery/input_suspend`, `usb/input_suspend`, `battery/constant_charge_current`) were lost.
- Node snapshots filter the node list in one pass and clean the values in one pass instead of starting about eleven processes per node. The output is identical; on a 300-node test tree it ran 3.7 times faster.
- LAYER 6e runs only when two snapshots (timed during this scan), its test budget and a 60-second margin fit before the deadline, and logs why when it is skipped.
- The safety timer now stops the scan 300 seconds after the deadline instead of 120, the same as the wake lock, so a switch test started just before the deadline and the final report both fit.

## v7.3.12

Fixed
- A firmware %-limit that holds by draining the battery while plugged is no longer the top pick when a verified cut or bypass exists. After the limit engages AMPS reads the battery current three times; two discharge readings mark it. A Galaxy A22 5G (SM-A226B) held `batt_full_capacity` at 80% while losing 100 to 290 mA, so it fell to 79% and recharged every few minutes. With no other switch the limit is still recommended and labelled as discharging. `prioritizeBattIdleMode=no` in ACC's config keeps the old order.
- The MediaTek `current_cmd` switch is saved as `/proc/mtk_battery_cmd/current_cmd 0::0 0::1`, the setup it was tested with. It was saved with `/proc/mtk_battery_cmd/en_power_path 1 0` added, which turns the power path off when ACC pauses, so the phone ran from the battery. It is not offered when the current cannot be read.
- The pinnable line for the recommended switch comes from that switch's own test record. A label that is not a file path, such as `mtk-current_cmd`, found no line and the %-limit line was emitted under its name.

## v7.3.11

Fixed
- On phones whose kernel reports the USB-C port, attachment now comes from the port itself once ACC has seen it work on that boot: a charger is attached while the port has a partner and the phone is the power sink. A Poco X6 Pro kept reporting a 5 V bus for over an hour with nothing plugged in, so the bus-voltage check alone still read it as plugged. A USB accessory the phone powers (OTG) is not counted as a charger. Phones without that port data keep the 7.3.10 rule.

## v7.3.10

Fixed
- A charger supply that reports PRESENT=1 with no input and exactly 0 V on its own bus no longer counts as a plugged cable. A Poco X6 Pro (MT6897) kept `usb/present=1` after the cable was pulled, so AMPS treated an unplugged phone as plugged. An input cut keeps bus voltage, so a phone whose charging is cut still reads plugged.

## v7.3.4

Fixed
- A Quick scan can no longer end with "no switch" while a switch it put aside is untested. Input-cut switches deferred on a fast charger are now tested whenever the stress test discards every finalist.
- The stress test judges a switch by the charging current, not by whether the node reads back the exact string written. A node whose read-back never matches (a kernel that formats it differently, or firmware that rewrites it) is written once and left alone for 20 s; if charging stays off it passes and goes on to the pause/resume cycles, if charging comes back it is still discarded.
- Fast-charger detection reads the supply that is actually online, plus its measured bus voltage (7 V or more counts as fast), instead of the usb supply's type when usb is offline.
- The CHARGER box no longer reads an input ceiling from a supply that reports itself offline, and never prints CONTRACT COLLAPSED while the battery is measured taking more than that ceiling.

## v7.3.3

Folds v7.3.2 into the version bundled with ACC rc25 and AccA 2.0.1-rc24. Changes below are since v7.3.1.

Fixed
- Motorola MediaTek phones: the on/off current flag is recognised, written as 0 or 1, and released after an interrupted scan instead of staying latched.
- Firmware-owned nodes (thermal throttle, live charge-current vote) are reported and left alone instead of written.
- Charger re-detection runs only on a supply that is really dead, so a working fast-charge contract is never dropped.
- Phones that report battery current in mA and control nodes in uA (OnePlus 7 Pro, OnePlus 8 Pro) no longer fail the baseline. Battery and input current are read on separate, verified scales.
- A failed or malformed current read no longer counts as a hold or as charging recovered.
- A failed baseline asks you to check the charger and settings instead of blaming the charger's negotiation.

Added
- Every restore is logged to `amps-restore.log` with its reason.
- `AMPS_CURRENT_UNIT` and `AMPS_INPUT_UNIT` overrides for drivers whose units are known.

Changed
- Right after a restore, AMPS says the charging result is not in yet instead of reporting a failure.

## v7.3.1

Everything since v7.2.4, the version published with ACC rc23. Folded into one release.

Added
- Native `%`-limit finalists are functionally cycled instead of being confirmed on the engage reading alone: baseline first, then the start/stop pair, pause confirmed on the current anchor, a hold re-checked for leaks, the limit cleared and charging required back within 30 s, twice.
- Finalists are pause/resume cycled after the hammer, not only hammered.
- Verdicts that mean "could not measure" are separate from verdicts that mean "failed". `INCONCLUSIVE` and `NO-BASELINE` leave a finalist alone; `NO-PAUSE`, `LEAK`, `RESUME-FAIL`, `CYCLE-NO-PAUSE`, `CYCLE-RESUME-FAIL`, `WRITE-REJECTED` and `RESTORE-FAIL` discard it and re-pick.
- A finalist that was never verified downgrades the recommendation to needs-test.
- Multi-node picks are stressed as a group, written, held and restored together.
- A discarded finalist is removed from every candidate list and the next-best is promoted.
- Thermal-level nodes are discarded before the hammer runs, not after a cool run reads clean.
- Every copy of the engine prints a content id beside its version, so a stale copy cannot hide behind a truthful `V=` line.
- `--blacklist` remove exits 1 when the danger list cannot be rewritten, instead of printing success.

Fixed
- A probe-collapsed `0` was recorded as a current-limit node's original value, so a restore replayed `0` and left the port taking no input current with nothing reporting a fault.
- The charger-recovery path wrote `0` to a node it had never snapshotted.
- Charger speed was reported off a port the probes had left capped; the scan restores through `icl_repair` first.
- A battery-current sample above the charge IC's ceiling was blamed on the cable instead of being called stale, and it also wrongly flagged the input sample.
- The collapsed-contract verdict claimed "runs at 9V or more" for every port type; it is HVDCP-only.
- An unknown resume state read as `ok`, and a `STUCK` could be masked by a later `OK`.
- A discarded finalist survived in `CFG_LEVEL` and in the on-disk registry, so the same node could be recommended again.
- Picking the next-best finalist could return an empty entry.
- The group path rejected values containing a separator, skipped relative node names and could record an empty original.
- A `THROTTLE` hold ran a resume check that does not apply to it.
- Charger detection ignored a `usb` parent.
- The voltage-cap probe is gone: writing `battery/voltage_max` is not reversible enough to be a candidate.
- Resume-check labels name the group and node count they came from.

Changed
- Deny lists widened: `charging_policy`, `/maxfg/`, `dp_dm`, `apsd`, `hvdcp`, `pe_start`, `pairing`, `connector_type`, `adapter_cc`, `_state$`, `_status$`, `_type$`, `_reason$`, `force_.*update`, `_update_ops`, `first_usage`, `usage_date`, `comp_clamp`, `toggle_stat`.
- Comments stripped from the shipped script: 3943 lines to 3610, while code lines went up from 3384 to 3474.

Validated on Mi A3 and Pixel 6a at 5 V plus focused Pixel native-limit cycles at 9 V; self-test 175/175 on both, and deep scans on both reproduce their expected verdicts.

## v7.2.4 and earlier

Folded into the ACC release notes in `changelog.md`.
