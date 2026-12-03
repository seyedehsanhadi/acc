#!/system/bin/sh
# Advanced Charging Controller Daemon (accd)
# Copyright 2017-2024, VR25
# License: GPLv3+


. $execDir/acquire-lock.sh
_dev=/data/adb/vr25/acc-data/logs/daemon-events.log
[ "$(wc -l < $_dev 2>/dev/null || echo 0)" -lt 400 ] 2>/dev/null || { tail -200 $_dev > $_dev.$$ && mv -f $_dev.$$ $_dev; } 2>/dev/null || :
echo "$(date +%s) $(date +%F_%T) start pid=$$ args=[${*:-}] ver=$(sed -n s/versionCode=//p $execDir/module.prop 2>/dev/null) boot_s=$(cut -d. -f1 /proc/uptime)" >> $_dev 2>/dev/null || :
rm -f $TMPDIR/.handover 2>/dev/null || :
rm -f $TMPDIR/.stopped-by-user 2>/dev/null || :


# rc21: the daemon runs under `set -u`, so touching an unset variable is fatal -- and these come
# from $TMPDIR/.batt-interface.sh, a tmpfs cache that is absent on every boot and can also go
# missing on its own. When it is, the daemon aborted at init with
# `accd.sh: currFile: parameter not set` and exited through exxit. That is the worst possible
# moment to die: any charge switch left cut STAYS cut, the charger reads offline, and a dead
# daemon cannot release it -- the phone then discharges on a live cable and survives reboots.
# Reproduced on a Mi A3 while chasing the "drains rather than charges" field report.
# acc-switch-scan.sh already predeclares these for the same reason; the daemon did not.
# Empty is the correct default: every consumer already treats an empty currFile/battStatus as
# "unknown" and falls back to a direct read.
: ${currFile:=}
: ${battStatus:=}
: ${ampFactor_:=}


_INIT=false

case "$*" in
  *-i*) _INIT=true;;
  # rc22: rebuild when the cache is UNUSABLE, not merely when it is absent. The old test was -f,
  # which an empty file passes -- so a truncated cache left _INIT false, the daemon sourced nothing,
  # and it ran blind on fail-safe defaults with no way back short of deleting the file or rebooting.
  # There is a real path to that state: the cache is written with a truncating redirect, so a crash
  # or a kill between the truncate and the write leaves it zero-length for good.
  # The consequence is not subtle. With battCapacity unset, batt_cap coerces to 100, _ge_pause_cap
  # is then always true, and a daemon started in that state pauses charging permanently.
  # Found on both test phones at once: acc -i returned nothing on either, because every CLI call
  # sources this same file, while the already-running daemons kept working from memory and looked
  # perfectly healthy.
  # battCapacity is the right sentinel: the init block below exits rather than write the cache
  # without one, so its presence means the file was written completely.
  *) { [ -s $TMPDIR/.batt-interface.sh ] \
       && grep -q '^battCapacity=' $TMPDIR/.batt-interface.sh 2>/dev/null; } || _INIT=true;;
esac


if ! $_INIT; then


  _charge_once_unplugged() {
    local i= v= seen=false
    # online=0 can be our own input cut. Remember only physical presence nodes
    # observed attached during this session; an idle wireless node proves nothing.
    if present; then
      for i in ${_presentF:-}; do
        present_node $i || continue
        case " ${_oncePresentF:-} " in *" $i "*) ;; *) _oncePresentF="${_oncePresentF:-} $i";; esac
      done
      return 1
    fi
    # A node that still reads 1 but no longer passes present_node (duchamp's usb/present at 0V, a
    # Samsung slate receiver) is detached; only an unreadable node keeps the target.
    for i in ${_oncePresentF:-}; do
      present_node $i && return 1
      v=; { read -r v < "$i"; } 2>/dev/null || :
      case "$v" in 0|1) ;; *) return 1;; esac
      seen=true
    done
    # Without physical evidence, keep the requested target. Cancel/restart still works.
    $seen
  }


  _ge_cooldown_cap() {
    case ${capacity[1]-} in ''|*[!0-9]*) return 1;; esac
    # Same domain rule the pause and resume comparators enforce, which this one never got: a
    # capacity is valid ONLY as a percent or as millivolts. Cooldown's percent range runs to 101,
    # not 100, because 101 is how it says "disabled" -- rejecting it here would turn the documented
    # off switch into a garbage value.
    #
    # Out-of-range already ended up harmless by arithmetic rather than by intent: 150 fails
    # `-gt 3000`, so it is compared as a percent that batt_cap can never reach, and cooldown simply
    # never engages. Stating it makes the fail direction deliberate -- return 1, do not throttle --
    # instead of a coincidence that the next refactor could quietly invert.
    { [ ${capacity[1]} -le 101 ] || { [ ${capacity[1]} -gt 3000 ] && [ ${capacity[1]} -le 5000 ]; }; } || return 1
    if [ ${capacity[1]} -gt 3000 ]; then
      [ $(volt_now) -ge ${capacity[1]} ]
    else
      [ $(batt_cap) -ge ${capacity[1]} ]
    fi
  }


  # rc(6.4): a capacity value is valid ONLY as 0-100 (percent) or 3001-5000 (mV). A
  # numeric-but-out-of-range value (a hand-edited 99999999, or 150) passes the non-numeric
  # guard, is then read as mV, and makes the daemon NEVER pause / ALWAYS resume = overcharge.
  # write-config clamps on write, but the daemon re-sources the raw config every loop, so each
  # comparator below range-guards INLINE (kept self-contained -- no shared helper to extract).

  _ge_pause_cap() {
    # fail safe: an empty/unset OR non-numeric pause_capacity must read as "at or
    # above the limit" so charging is paused, never left running above an unknown
    # or garbage limit -- a malformed value would otherwise make the numeric test
    # below error out and silently skip the pause (overcharge).
    case ${capacity[3]-} in ''|*[!0-9]*) return 0;; esac
    { [ ${capacity[3]} -le 100 ] || { [ ${capacity[3]} -gt 3000 ] && [ ${capacity[3]} -le 5000 ]; }; } || return 0
    if [ ${capacity[3]} -gt 3000 ]; then
      [ $(volt_now) -ge ${capacity[3]} ]
    else
      [ $(batt_cap) -ge ${capacity[3]} ]
    fi
  }


  # THE SAME QUESTION, ASKED OF THE FUEL GAUGE RATHER THAN OF ANDROID.
  #
  # _ge_pause_cap answers "should charging be paused", and for that it is right to prefer the level
  # Android shows the user. The end of a one-time charge is a different question: "did this charge
  # ever reach its target". batt_cap prefers dsys_batt, and Android's level FALLS BACK a point as
  # soon as charging stops, so the moment the cap is reached the answer flips to false and stays
  # false - the level cannot rise again, because the pause that answer caused is what stops it.
  #
  # Device-proven on a Pixel 6a, charge-once to 49%: the daemon paused correctly at the target and
  # then sat on the throwaway config indefinitely, with battery/capacity reading 49, batt_cap
  # reading 48, and capacity[3]=49. That is the Fairphone 5 report ("it ignores the charging limit
  # after a one-time charge") with no aged pack needed - a one-point disagreement is enough.
  #
  # The kernel percent is the gauge's own number and does not step back when the charger stops, so
  # it is the honest source for "is this charge over". Unreadable or garbage reads as reached: the
  # consequence is restoring the user's real config, which is the safe direction.
  _ge_pause_cap_raw() {
    local _rc= _n= _best=-1
    case ${capacity[3]-} in ''|*[!0-9]*) return 0;; esac
    [ ${capacity[3]} -le 100 ] || return 0
    # EVERY level source, and the HIGHEST of them wins.
    #
    # One node is not enough, because the sources disagree and the disagreement outlives the charge.
    # Measured on a Pixel 6a stuck at a one-time target of 44%: $battCapacity is maxfg/capacity and
    # read 43 while battery/capacity read 44 and Android's own level read 44 - and batt_cap returned
    # 43 as well, because its cache is KEYED on the kernel percent, so a stale Android reading is
    # pinned there for as long as that kernel node does not move. Once the pause lands, nothing
    # moves again: the level cannot rise, so whichever source is low stays low for ever and the
    # mode never ends. Asking one node just moves the deadlock to a different phone.
    #
    # Reaching the target once is enough, and ending the mode only restores the user's own config,
    # so the high reading is the safe one to believe. An unreadable set reads as reached for the
    # same reason.
    for _n in "${battCapacity:-}" "${ACC_PSY:-/sys/class/power_supply}"/battery/capacity; do
      [ -n "$_n" ] || continue
      # KEEP THE VALUE READ AT EOF. A node with no trailing newline hands read a non-zero status
      # with the data already in _rc, and "|| _rc=" wiped it -- both sources then looked
      # unreadable, _best stayed -1, and the helper answered "reached" on an unfinished charge.
      _rc=; { read -r _rc < "$_n"; } 2>/dev/null || :
      case ${_rc:-x} in ''|*[!0-9]*) continue;; esac
      [ "$_rc" -gt "$_best" ] && _best=$_rc
    done
    [ "$_best" -lt 0 ] && return 0
    [ "$_best" -ge ${capacity[3]} ]
  }


  system_charge_policy_active() {
    local _p _v
    for _p in "${ACC_PSY:-/sys/class/power_supply}"/*/charging_policy; do
      [ -r "$_p" ] || continue
      _v=; { read -r _v < "$_p"; } 2>/dev/null || :
      case ${_v:-x} in ''|x|*[!0-9]*) continue;; esac
      [ "$_v" -gt 1 ] 2>/dev/null && return 0
    done
    return 1
  }


  probe_due() {
    # True when the pause point is close enough that ACC will actually need a switch soon, so the
    # discovery sweep is worth the interruption it costs.
    #
    # Fails OPEN - returns true - on an empty, non-numeric or millivolt-domain pause setting, and on
    # an unreadable gauge. Discovery must never be blocked by a value we cannot read; the worst case
    # of failing open is the behaviour that shipped before this guard existed.
    local _c=
    # Android 16+ exposes the OS charge-control owner here. Values above DEFAULT (1) mean the
    # platform has an active policy; probing switches underneath it makes two controllers fight.
    system_charge_policy_active && return 1
    case "${capacity[3]-}" in ''|*[!0-9]*) return 0;; esac
    [ "${capacity[3]}" -le 100 ] 2>/dev/null || return 0
    _c=$(batt_cap 2>/dev/null)
    case "${_c:-x}" in ''|x|*[!0-9-]*) return 0;; esac
    [ "$_c" -ge $(( ${capacity[3]} - 5 )) ] 2>/dev/null
  }

  temp_now() {
    # D10: an empty or garbage read is coerced to 250 (25.0C) so that a transient sensor blip cannot
    # turn `[ $(temp_now) -lt N ]` into a syntax error, which under set -eu kills the daemon. The
    # benign value is deliberate and stays: a high one would fabricate a permanent thermal pause out
    # of a dead sensor, which is the more dangerous direction. rc19: builtin read, no cat spawn.
    #
    # rc22: but 250 is a FABRICATED 25.0C, and while it is in force the temperature limit is not
    # being enforced at all -- every max_temp test passes and nothing anywhere says so. That is the
    # one property this had in common with the cache bug: a fail-safe default that is indistinguish-
    # able from a real reading. The value is unchanged; the outage is now on the record. Logged on
    # the transition only, so a permanently dead sensor costs one line rather than one per loop, and
    # written straight to the flight log rather than through flight_rec() to keep temp_now free of
    # any call that could lead back into it.
    local _t=
    _t=$(temperature_now)
    case "$_t" in
      ''|*[!0-9-]*)
        _t=250
        if [ ! -f $TMPDIR/.temp-blind ]; then
          true > $TMPDIR/.temp-blind 2>/dev/null || :
          echo "$(date +%s 2>/dev/null),,,,,,,temp-sensor-unreadable-limit-not-enforced"             >> "$dataDir/logs/flight.log" 2>/dev/null || :
        fi
        ;;
      *)
        if [ -f $TMPDIR/.temp-blind ]; then
          rm -f $TMPDIR/.temp-blind 2>/dev/null || :
          echo "$(date +%s 2>/dev/null),,,,,,,temp-sensor-readable-again"             >> "$dataDir/logs/flight.log" 2>/dev/null || :
        fi
        ;;
    esac
    echo "$_t"
  }


  _thermal_trace() {
    # Record predicate transitions, not every poll; these are decisions, not physical proof.
    local _key=
    local _old= _up=? _rest= _file=${dataDir:-}/logs/thermal-decisions.log
    case "$1" in
      hysteresis) _old=${_THERM_TRACE_HOLD-};;
      max-guard) _old=${_THERM_TRACE_GUARD-};;
      *) return 0;;
    esac
    # Exclude changing temperature from the key: retain exact readings at transitions.
    _key="$3|${temperature[1]-}|${temperature[2]-}|${mtReached:-false}"
    [ "$_old" != "$_key" ] || return 0
    [ -n "${dataDir:-}" ] && [ -d "$dataDir/logs" ] || return 0
    read -r _up _rest < /proc/uptime 2>/dev/null || :
    printf 'epoch=%s up=%s pid=%s predicate=%s source=%s temp_deci_c=%s max_c=%s resume_c=%s latched=%s result=%s\n' \
      "$(date +%s)" "$_up" "$$" "$1" "${temp:-unknown}" "$2" "${temperature[1]-}" "${temperature[2]-}" "${mtReached:-false}" "$3" >> "$_file" 2>/dev/null || return 0
    case "$1" in hysteresis) _THERM_TRACE_HOLD=$_key;; max-guard) _THERM_TRACE_GUARD=$_key;; esac
    if [ "$(wc -l < "$_file" 2>/dev/null)" -gt 200 ] 2>/dev/null; then
      tail -n 100 "$_file" > "$_file.tmp" 2>/dev/null && mv -f "$_file.tmp" "$_file" 2>/dev/null || :
    fi
    return 0
  }

  _temp_hold() {
    # rc22: true only when the pack is PROVABLY at or above max_temp, i.e. a thermal pause is in
    # force and charging must NOT be turned back on.
    #
    # Three paths re-enable charging on a capacity test alone: the EXIT trap, the init release of a
    # left-cut switch, and generic_rearm. Their shared reasoning -- "the level is below the pause
    # level, so a release can never overcharge" -- is correct for a CAPACITY pause and blind to
    # every other kind. With the pack over max_temp and the level anywhere under pause_capacity
    # (the ordinary case), each of them turns charging back on while the thermal pause is still
    # meant to be holding. Field report on a sweet: repeated re-enables at 40.4-41.4C against
    # max_temp 40, one of them logged as `init release ... (left cut, level 64 < pause 75)` -- a
    # decision made on capacity with no temperature term in it at all.
    #
    # Deliberately one-sided: any doubt returns FALSE (no hold). Blocking a release on a sensor we
    # cannot read would resurrect the bug the init block at the bottom of this file exists to fix
    # -- switch left cut, charger reading offline, phone discharging on a live cable across
    # reboots. Refusing to release is the dangerous direction; only a positive over-temperature
    # reading is allowed to block one. So this reads the node itself rather than going through
    # temp_now(), whose 250 fallback would fabricate a hold out of a dead sensor.
    #
    # Safe at all three sites because a live main loop still owns the eventual release: it resumes
    # as soon as the pack cools. The one case where no daemon remains -- `acc -D stop` while hot --
    # already behaves this way for capacity (see the EXIT trap), where leaving the switch held and
    # letting a replug clear it is the documented, safer trade-off.
    local _th= _result=1
    case ${temperature[1]-} in ''|*[!0-9]*) return 1;; esac
    _th=$(temperature_now)
    case ${_th:-x} in ''|*[!0-9-]*) return 1;; esac
    if [ "$_th" -ge $(( ${temperature[1]} * 10 )) ] 2>/dev/null; then
      _result=0
      command -v _thermal_trace >/dev/null && _thermal_trace max-guard "$_th" hold || :
    else
      command -v _thermal_trace >/dev/null && _thermal_trace max-guard "$_th" free || :
    fi
    return "$_result"
  }

  _temp_shutdown_check() {
    # rc24: THE THERMAL CUTOFF MUST NOT BE REACHABLE ONLY FROM is_charging().
    #
    # This block lived inline in is_charging(), and the firmware-limit branch `continue`s
    # before is_charging() is ever called -- the same `continue` that has now swallowed
    # allowIdleAbovePcap, idleApps, auto_shutdown, mask_capacity and the charging limits in
    # turn. So on every phone with a native charge limit, shutdown_temp was accepted, written
    # to the config, displayed by AccA, and enforced by nothing: the pack could pass
    # shutdown_temp on the default Pixel path and the daemon would never power the phone off.
    # A copy existed under leak_backstop, which is a conditional repair path and not where a
    # thermal cutoff belongs.
    #
    # One definition, called from both paths, so the two cannot drift the way the mcc and mcv
    # gates did. Every guard below is preserved verbatim; nothing here is new logic.
    # Coerce a garbage/empty shutdown-temp so a hand-edited / partially-migrated config cannot
    # trigger a SPURIOUS shutdown (non-numeric -> arithmetic 0 -> the -lt test fails -> shutdown).
    _st=${temperature[3]}; case "$_st" in ''|*[!0-9]*) _st=55;; esac
    # rc20 CRITICAL: BAND-check too, not just "is it a number". A low NUMERIC shutdown_temp
    # (st=9) is a number, passes the guard above, and then "temp >= 9C" is true at any room
    # temperature -- so the daemon powers the phone off on its very next loop. write-config
    # clamps this on the write path, but the daemon is the last line of defence for a config
    # that never went through it: a hand edit, a restored/older backup, a partially written
    # file, or another tool. Device-proven: st=9 fired the shutdown branch at 26C.
    # Battery temperatures are always Celsius here (no millivolt domain), so a fixed sane
    # band is safe; anything outside it is garbage, not a user preference.
    { [ "$_st" -ge 40 ] && [ "$_st" -le 70 ]; } 2>/dev/null || _st=55
    # rc21 CRITICAL: only ever power the phone off on a reading we actually TRUST.
    #
    # This line used to be `[ $(temp_now) -lt $(( _st * 10 )) ] || shutdown`, with the
    # substitution UNQUOTED. When the temperature read came back empty the word disappeared, so
    # the shell saw `[ -lt 550 ]`, which is not a valid test -- mksh returns 2 ("unexpected
    # operator/operand"), that counts as false, and the `||` powered the phone off. The check
    # failed OPEN, in the worst possible direction: an unreadable sensor was treated as an
    # overheating battery.
    #
    # temp_now coerces a bad read to 250, so this looked impossible; it is not. The relative
    # sysfs paths (temp=battery/temp, battStatus=battery/status) all resolve against the daemon's
    # CWD, and when that goes the reads fail together and the function's own output is lost with
    # them. Device-proven on a Mi A3: `accd shutdown` logged with level=, temp= AND status= all
    # empty, config perfectly sane (shutdown_temp 55) and the battery at 31C, immediately
    # followed by ShutdownActivity in logcat. It powered the phone off four times.
    #
    # Now: read once, demand a plain number, and only compare a value we have. No reading means
    # no shutdown -- max_temp still pauses charging, so nothing is left unprotected. A thermal
    # cutoff that cannot read the thermometer must do nothing, never fire.
    _tn=$(temperature_now 2>/dev/null) || _tn=
    case "${_tn:-x}" in ''|*[!0-9-]*) _tn=;; esac
    [ -z "$_tn" ] || [ "$_tn" -lt $(( _st * 10 )) ] || shutdown
  }



  _le_pause_cap() {
    case ${capacity[3]-} in ''|*[!0-9]*) return 1;; esac
    { [ ${capacity[3]} -le 100 ] || { [ ${capacity[3]} -gt 3000 ] && [ ${capacity[3]} -le 5000 ]; }; } || return 1
    if [ ${capacity[3]} -gt 3000 ]; then
      [ $(volt_now) -le ${capacity[3]} ]
    else
      [ $(batt_cap) -le ${capacity[3]} ]
    fi
  }


  _lt_pause_cap() {
    case ${capacity[3]-} in ''|*[!0-9]*) return 1;; esac
    { [ ${capacity[3]} -le 100 ] || { [ ${capacity[3]} -gt 3000 ] && [ ${capacity[3]} -le 5000 ]; }; } || return 1
    if [ ${capacity[3]} -gt 3000 ]; then
      [ $(volt_now) -lt ${capacity[3]} ]
    else
      [ $(batt_cap) -lt ${capacity[3]} ]
    fi
  }


  _gt_resume_cap() {
    case ${capacity[2]-} in ''|*[!0-9]*) return 0;; esac
    { [ ${capacity[2]} -le 100 ] || { [ ${capacity[2]} -gt 3000 ] && [ ${capacity[2]} -le 5000 ]; }; } || return 0
    if [ ${capacity[2]} -gt 3000 ]; then
      [ $(volt_now) -gt ${capacity[2]} ]
    else
      [ $(batt_cap) -gt ${capacity[2]} ]
    fi
  }


  _le_resume_cap() {
    if $mtReached && _lt_pause_cap; then
      return 0
    fi
    # fail safe: an empty/unset OR non-numeric resume_capacity must read as "do
    # not resume", so a bad/garbage config can never re-enable charging on its own
    case ${capacity[2]-} in ''|*[!0-9]*) return 1;; esac
    { [ ${capacity[2]} -le 100 ] || { [ ${capacity[2]} -gt 3000 ] && [ ${capacity[2]} -le 5000 ]; }; } || return 1
    if [ ${capacity[2]} -gt 3000 ]; then
      [ $(volt_now) -le ${capacity[2]} ]
    else
      [ $(batt_cap) -le ${capacity[2]} ]
    fi
  }


  _thermal_hold_active() {
    # Keep verifying a thermal cut through its hysteresis band. At resume_temp, leave the
    # thermal latch intact so _le_resume_cap can still release above resume_capacity.
    #
    # Same threshold guard its sibling _temp_hold carries. Every call site today sits after
    # is_charging's per-loop coercion, so temperature[1] is numeric by then - but the sibling does
    # not rely on that, and an arithmetic error here would abort the loop rather than answer "no
    # hold". The latch is a plain assignment, so no call site may wrap this in $( ) or a pipeline:
    # mtReached would be set in the subshell and lost.
    local _t=
    case ${temperature[1]-} in ''|*[!0-9]*) return 1;; esac
    _t=$(temperature_now)
    case ${_t:-x} in ''|*[!0-9-]*) return 1;; esac
    if [ $_t -ge $(( ${temperature[1]} * 10 )) ]; then
      mtReached=true
      command -v _thermal_trace >/dev/null && _thermal_trace hysteresis "$_t" hold || :
      return 0
    fi
    if $mtReached && [ $_t -gt $(( ${temperature[2]} * 10 )) ]; then
      command -v _thermal_trace >/dev/null && _thermal_trace hysteresis "$_t" hold || :
      return 0
    fi
    command -v _thermal_trace >/dev/null && _thermal_trace hysteresis "$_t" free || :
    return 1
  }


  _le_shutdown_cap() {
    local _sd= _rs=
    case ${capacity[0]-} in ''|*[!0-9]*) return 1;; esac
    # rc20 CRITICAL: refuse to act on an INCONSISTENT shutdown level, not just a non-numeric
    # one. A numeric but absurd value (a hand-edited 99, a restored/foreign config, a partial
    # write) passes the guard above and then powers the phone OFF at a high battery level --
    # the same class of hole that let a numeric shutdown_temp=9 shut the phone down at room
    # temperature. write-config enforces shutdown < resume on the write path; this is the
    # daemon-side equivalent for a config that never went through it. Compared within one
    # domain only (percent <=100 vs millivolt >3000), so mV configs are unaffected, and the
    # legitimate low-battery protection (e.g. 5% with resume 65%) is untouched.
    _sd=${capacity[0]}; _rs=${capacity[2]-}
    case "$_rs" in ''|*[!0-9]*) _rs=;; esac
    if [ $_sd -gt 3000 ]; then
      [ $_sd -le 5000 ] || return 1
      [ -z "$_rs" ] || [ $_rs -le 3000 ] || [ $_sd -lt $_rs ] || return 1
      [ $(volt_now) -le $_sd ]
    else
      [ $_sd -le 100 ] || return 1
      [ -z "$_rs" ] || [ $_rs -gt 3000 ] || [ $_sd -lt $_rs ] || return 1
      [ $(batt_cap) -le $_sd ]
    fi
  }


  # rebootResume loop-guard (rc15): return 0 (ok to reboot) for at most 2 attempts, then 1 (capped),
  # so a reboot-to-resume that never actually fixes charging can NOT reboot the phone forever (which
  # on some phones ends in a Qualcomm CrashDump/EDL). The counter persists across reboots (dataDir)
  # and is cleared by a healthy charging resume, so a genuine one-off reboot is never penalized.
  _reboot_resume_allowed() {
    local _rrc
    _rrc=$(cat "$dataDir/.reboot-resume-count" 2>/dev/null || echo 0)
    case ${_rrc:-0} in ''|*[!0-9]*) _rrc=0;; esac
    [ "$_rrc" -lt 2 ] || return 1
    echo $(( _rrc + 1 )) > "$dataDir/.reboot-resume-count" 2>/dev/null || :
    sync 2>/dev/null || :
    return 0
  }


  _uptime() {
    [ $(cut -d '.' -f 1 /proc/uptime) -ge $1 ]
  }


  _tick() {
    # rc19 (standby): the shared 1-second wait for every nap. Each tick used to be a sleep
    # spawn plus a stat spawn (config-mtime watch) -- roughly 200k forks a night doing
    # nothing. Now: a timed builtin read on the daemon's wake fifo (zero forks; writing
    # anything to $TMPDIR/.wake wakes the daemon instantly), and the config watch is the
    # builtin -nt test against a tmpfs ref file the caller refreshes at nap start.
    # Returns 1 (break the nap) when the config changed; degrades to sleep if the fifo
    # could not be created at init. mksh read -t returns >128 on timeout -- swallowed.
    if $hasWakeFifo; then
      read -t ${1:-1} -u9 _wk 2>/dev/null && return 1
    else
      sleep ${1:-1}
    fi
    [ ! $config -nt $TMPDIR/.nap-ref ]
  }


  _nap() {
    # fix10: interruptible sleep. The daemon already re-reads the config every loop,
    # so the only thing delaying a settings change is this wait. Wake as soon as the
    # config file changes, so AccA edits (limits, temps, switch, ...) apply within
    # ~1s -- live, no daemon restart, no UI freeze. rc19: fork-free ticks (see _tick);
    # xtrace is silenced inside the wait so the log does not grow 3 lines per second.
    local left=${1:-5}
    case $left in ''|*[!0-9]*) left=5;; esac
    true > $TMPDIR/.nap-ref 2>/dev/null || :
    set +x
    while [ $left -gt 0 ]; do
      left=$((left - 1))
      _tick || break
    done
    set -x
  }


  _nap_idle() {
    # fix#293 (deep sleep): when the device is UNPLUGGED and nothing is actionable,
    # waking the CPU every few seconds keeps it out of deep sleep and drains the
    # battery. Wait much longer here, but stay fully interruptible:
    #   - break within ~1s of a charger being plugged in (online polled each second),
    #   - break within ~1s of a config edit (config mtime watched, same as _nap),
    # so plugging in / changing settings still responds fast. The discharge-side
    # shutdown_capacity check is unaffected: the caller only takes this longer path
    # when no shutdown action is pending, and re-reads config + re-checks every wake.
    # Degrades safely to a plain countdown if stat/online are unavailable.
    # rc19: fork-free ticks (_tick) + a cached, builtin-read present() -- this loop used to
    # spawn sleep+stat+ls+grep+cat every second, all night, on every unplugged phone.
    local left=${1:-60} _pt=0 _nu0= _nun= _nuf= _ndl=${1:-60} _nst=${temperature[3]-55}
    case $left in ''|*[!0-9]*) left=60;; esac
    case $_ndl in ''|*[!0-9]*) _ndl=60;; esac
    case $_nst in ''|*[!0-9]*) _nst=55;; esac
    _nst=$(( _nst * 10 ))
    true > $TMPDIR/.nap-ref 2>/dev/null || :
    read -r _nu0 _nuf < /proc/uptime 2>/dev/null || _nu0=
    _nu0=${_nu0%.*}
    case $_nu0 in ''|*[!0-9]*) _nu0=;; esac
    set +x
    # rc22c: poll present() every Nth tick, not every tick.
    #
    # present() is CHEAP only when a node reports 1. Unplugged, nothing does, so it falls through to
    # online() - and a power_supply */online read is not a file read, it calls into the charger
    # driver. On a Snapdragon 665 that is an I2C round trip, and this loop ran it once a second all
    # night. Measured on a Mi A3, unplugged, 120s windows: 69 CPU ticks against rc21's 49, a 40%
    # idle regression; a build that skipped the sweep measured a third of that.
    #
    # The saving is taken HERE and not inside present(), because narrowing what present() accepts as
    # evidence is how the fuxi drain-while-charging bug happens - t47 exists to reject exactly that,
    # and it rejected the attempt. Polling less often changes no semantics at all: present() and
    # online() answer precisely as before, just less frequently.
    #
    # The cost is latency noticing a cable, 1s worst case becoming ${presentEvery:-5}s, against a
    # loop that runs at 9s intervals once plugged. rc25: the tick itself now waits the same
    # ${presentEvery:-5}s instead of 1s. The 1s wakeups between checks only re-tested the config
    # mtime; every acc/AccA config write also writes $TMPDIR/.wake, which ends the wait at once.
    # Measured on a Pixel 6a, awake, 5 min: 1s ticks cost 120 ms/min of daemon CPU on their own.
    _pt=${presentEvery:-5}
    case $_pt in ''|*[!0-9]*|0) _pt=5;; esac
    while [ $left -gt 0 ]; do
      left=$((left - _pt))
      # charger attached -> wake now so charging logic runs immediately. rc9: gate on
      # present (cable attached), not online -- an input-cut switch holds online=0 while
      # plugged, which kept the daemon in this 120s deep nap (delaying resume + config
      # edits). present stays 1 whenever the cable is in. Written "! present || break"
      # so the truly-unplugged case returns 0 under set -e, like _nap's mtime guard.
      {
        if [ -n "$_nu0" ]; then
          read -r _nun _nuf < /proc/uptime 2>/dev/null || _nun=
          _nun=${_nun%.*}
          case $_nun in ''|*[!0-9]*) :;; *) [ $(( _nun - _nu0 )) -lt $_ndl ] || break;; esac
        fi
        ! present || break
        _se_rd "${temp:-/nonexistent}"; _se_temp_decic "$_seraw"
        [ "$_setemp" = null ] || [ "$_setemp" -lt $_nst ] || break
      }
      # config changed -> wake now so AccA edits apply live (fifo write, or _tick's -nt test)
      _tick $_pt || break
    done
    set -x
  }


  _nap_native() {
    # rc23b: the nap every firmware-limit exit takes.
    #
    # The $nativeLimit branch `continue`s in two places, so it never reaches the deep-nap block at
    # the bottom of the loop that the generic switch path uses. Unplugged, that phone polled every
    # 9s all night with no cable attached and the firmware owning the limit -- nothing for the
    # daemon to enforce. Measured on rc23, screen off, no cable, 120s windows:
    #     Mi A3 (switch path, reaches the deep nap)      11, 11 ticks
    #     Pixel 6a (native path, never reached it)       84, 87 ticks
    #
    # One function rather than a copy at each exit: the bug being fixed IS one path missing what
    # the other does, and a second copy is a second chance to drift.
    #
    # The guard is the generic call site's, unchanged: a phone at or below shutdown_capacity keeps
    # the short cadence so the discharge-side shutdown is never delayed. _nap_idle breaks within
    # ~1s of a plug-in or a config edit, so resume and live edits are unaffected.
    if ! present && { ! _le_shutdown_cap || [ "${capacity[0]:-0}" -lt 1 ] 2>/dev/null; }; then
      _nap_idle $(_sd_nap)
    elif present 2>/dev/null && _gt_resume_cap 2>/dev/null && [ ! -f $TMPDIR/.minCapMax ]; then
      # rc23c: plugged and holding ABOVE the resume level is the overnight-on-charger state, and it
      # reached the firmware-limit path no more than the deep nap did. rc19 added _nap_hold for
      # exactly this and wired it into the loop bottom, which this branch never sees. Measured on
      # rc23, both phones plugged and held at their limit, 150s windows:
      #     Mi A3    (switch path, reaches _nap_hold)     3 passes
      #     Pixel 6a (firmware path, never reached it)   17 passes
      # Ten times the wakeups, all night, watching a level that moves about 1% an hour. The hold
      # breaks on unplug and on config edits within ~1s, so nothing about resume timing changes.
      _nap_hold 30
    else
      _nap ${loopDelay[1]:-9}
    fi
    # rc23c: clear the first-pass marker, exactly as the loop bottom does for the switch path.
    #
    # .minCapMax is touched once when the daemon starts (see the init block) and removed at the END
    # of the loop body. The $nativeLimit branch `continue`s long before that line, so on a
    # firmware-limit phone the marker was created and never cleared - and the hold above requires it
    # ABSENT. The result: the _nap_hold branch could never fire, on any Pixel, ever.
    #
    # Found by instrumenting every nap call site and reading which one the daemon reports taking.
    # With an 8-point hysteresis (pause 41, resume 33, holding at 41%) it still logged 16 SHORT and
    # zero HOLD, which ruled out my first theory that the test had parked the phone on the
    # pause/resume boundary. The file was simply there, from boot.
    #
    # Cleared AFTER the nap, not before, so the ordering matches the generic path: the first pass
    # after a start still takes the short cadence, and only later passes are eligible for the hold.
    rm $TMPDIR/.minCapMax 2>/dev/null || :
  }


  _sd_unplugged() {
    not_charging Discharging && return 0
    ! online && not_charging
  }

  _sd_nap() {
    case ${capacity[0]-} in ''|*[!0-9]*) echo ${idleDelay:-600}; return 0;; esac
    if [ ${capacity[0]} -ge 1 ] && [ ${capacity[0]} -le 100 ] && [ $(batt_cap) -le $(( ${capacity[0]} + 3 )) ]; then
      echo 60
    else
      echo ${idleDelay:-600}
    fi
  }

  auto_shutdown() {
    # rc23c: low-battery shutdown, as a function, because the firmware-limit path could not reach it.
    #
    # This was inline at the bottom of the main loop. The $nativeLimit branch `continue`s long
    # before that, so on every Tensor Pixel shutdown_capacity was accepted by AccA, written to
    # config, echoed back by acc -sp, and silently ignored. Both test phones, same config, same
    # night, unplugged until flat:
    #     Mi A3    shutdown_capacity=5 -> stopped at 5%, .sd-latched written
    #     Pixel 6a shutdown_capacity=5 -> ran to 1%, 81 samples under 6%, no latch ever created
    # Someone who sets 5% to keep the pack off the floor gets Android's own ~1% cutoff instead.
    #
    # The code did document the intent -- "Low-battery shutdown + thermal are handled by the
    # firmware/OS in this mode" -- but the thermal half of that was already wrong and rc23 fixed it
    # (t74/t75 pin it). This is the other half. Nothing about the logic changes; it moved.
    if _uptime 900 && _sd_unplugged; then
      if [ ${capacity[0]} -ge 1 ]; then
        # warnings
        ! $shutdownWarnings || {
          if [ ${capacity[0]} -gt 3000 ]; then
            [ $(grep -o '^..' $voltNow) -gt $(( ${capacity[0]%??} + 1 )) ] \
              || { notif "⚠️ WARNING: ~100mV to auto shutdown, plug the charger!" || :; shutdownWarnings=false; sleep ${loopDelay[1]}; }
          else
            [ $(batt_cap) -gt $(( ${capacity[0]} + 5 )) ] \
              || { notif "⚠️ WARNING: 5% to auto shutdown, plug the charger!" || :; shutdownWarnings=false; sleep ${loopDelay[1]}; }
          fi
        }
        # action
        # rc21: AT MOST ONE low-battery shutdown per discharge episode.
        #
        # Powering the phone off at shutdown_capacity and then doing it again every 15 minutes
        # (_uptime 900 is the only thing that was holding it back) makes the device unusable
        # exactly when someone needs it most: flat battery, powered back on for an emergency
        # call. The threshold has already done its job once; after that the user has clearly
        # chosen to keep using the phone, and that choice is theirs, not the module's.
        #
        # The latch lives in dataDir, NOT tmpfs, and is deliberate: tmpfs is wiped every boot,
        # so a tmpfs latch would clear on exactly the power-on it exists to protect and the
        # phone would shut down again 15 minutes later - the bug this fixes.
        #
        # It re-arms on its own. The else branch below clears it as soon as the level is back
        # ABOVE the threshold, which only happens after a real charge, so the next flat
        # battery is treated as a new episode and gets its shutdown. Nothing is permanently
        # disabled and no config key changes, so AccA and every existing config are untouched.
        #
        # Scoped to the CAPACITY branch on purpose. shutdown_temp keeps firing every time:
        # repeated overheating is a genuinely repeating hazard, a flat battery is not.
        if _le_shutdown_cap; then
          if [ -f $dataDir/.sd-latched ]; then
            ${isAccd:-false} && command -v _wlog >/dev/null 2>&1 \
              && _wlog "low-battery shutdown already fired this episode: leaving the phone on" || :
          else
            sleep ${loopDelay[1]}
            ! _sd_unplugged || {
              true > $dataDir/.sd-latched 2>/dev/null || :
              sync 2>/dev/null || :
              shutdown
            }
          fi
        else
          rm -f $dataDir/.sd-latched 2>/dev/null || :
        fi
      fi
    fi
  }


  _nap_hold() {
    # rc19 (standby): plugged-and-paused is the overnight-on-charger state -- nothing is
    # actionable until the battery drifts down to the resume level (about 1% per hour) or
    # the cable moves, yet the loop kept its 9s cadence all night. Hold in fork-free 1s
    # ticks like _nap_idle, but break on UNPLUG (present gone) instead of plug-in; config
    # edits still break within ~1s. Worst-case resume detection moves from 9s to ~30s
    # against a multi-hour drain curve -- nothing a battery can do in 30s matters here.
    local left=${1:-30} _pt=0
    case $left in ''|*[!0-9]*) left=30;; esac
    true > $TMPDIR/.nap-ref 2>/dev/null || :
    set +x
    # Same per-tick present() cost as _nap_idle, same gating. This loop's own comment already
    # accepts a 30s worst case for resume detection, so a ${presentEvery:-5}s poll is well inside
    # the tolerance it was designed around.
    while [ $left -gt 0 ]; do
      left=$((left - 1))
      _pt=$(( _pt + 1 ))
      if [ $_pt -ge ${presentEvery:-5} ]; then
        _pt=0
        present || break
      fi
      _tick || break
    done
    set -x
  }


  cap_idle_threshold() {
    # rc(6.3.1): guard unset/garbage pause_capacity (hand-corrupted config) -- return 1
    # (do not special-case idle) rather than let an unset ${capacity[3]} abort under set -u.
    case ${capacity[3]-} in ''|*[!0-9]*) return 1;; esac
    # The `pause > 60` / `pause > 3900mV` gates are GONE, and they were a real defect: they made
    # allowIdleAbovePcap=false do nothing across the exact range default-config.txt recommends it
    # for. That file says, forty lines apart:
    #     "If set to false, accd will avoid idle mode (if possible) when capacity > pause_capacity."
    #     "The recommended capacity range for long-term/forever-plugged is 40-60%."
    # and then the code required pause > 60, so every value in 40-60 turned the feature off. A
    # field report of a phone parked at 59% with pause=60, resume=40 and aiapc=false is exactly
    # this: 60 -gt 60 is false, so the daemon took the plain disable_charging branch and idled at
    # the limit instead of discharging toward resume. Nothing in the file ever justified the 60.
    #
    # THE OVERSHOOT MARGIN STAYS, and it is not cosmetic. The force-discharge branch this gates
    # (accd.sh ~1583) and the settle branch at ~1911 BOTH increment xIdleCount, and the budget is
    # only 2. They are mutually exclusive today solely because this returns false until the level
    # is at least pause+1, while the settle branch needs level <= pause. Relaxing to `>= pause`
    # would let both fire in ONE pass: the budget would be spent immediately, and site B's
    # enable_charging/disable_charging pair would toggle the switch at the limit -- which is the
    # sweet/M2101K6G churn (~40 toggles in 21 minutes) that the budget exists to stop.
    #
    # So this now means what the documentation says -- "capacity > pause_capacity" -- for every
    # pause value, instead of only above 60.
    if [ ${capacity[3]} -gt 3000 ]; then
      [ $(volt_now) -gt $(( ${capacity[3]} + 50 )) ]
    else
      [ $(batt_cap) -gt ${capacity[3]} ]
    fi
  }


  exxit() {
    exitCode=$?
    $persistLog && set +eu || set +eux
    rm $TMPDIR/.forceoff* 2>/dev/null
    echo accd 2>/dev/null > /sys/power/wake_unlock || :
    trap - EXIT
    [ -n "$1" ] && exitCode=$1
    echo "$(date +%s) $(date +%F_%T) exit pid=$$ code=$exitCode" >> $dataDir/logs/daemon-events.log 2>/dev/null || :
    [ -n "$2" ] && print "$2"
    command -v _cdthr_release >/dev/null 2>&1 && _cdthr_release now || :
    $persistLog || exec > /dev/null 2>&1
    # rc19: reset Android's battery overrides only if something actually set them (marker),
    # instead of unconditionally. rc20 CRITICAL: the marker is .dsys-override, written by
    # dsys_batt for EVERY set/unplug (mask, cooldown, charge-once), not the mask-only marker
    # -- on exit the daemon must never leave Android's battery state frozen.
    [ ! -f $TMPDIR/.dsys-override ] || { dsys_batt reset >/dev/null; rm -f $TMPDIR/.mask-on $TMPDIR/.mask-last $TMPDIR/.mask-n 2>/dev/null; } || :
    # $TMPDIR/.config is written here AND by acc.sh's -t path, but the two can
    # never be live together, so this does not need the per-process name that
    # .state.json / .parse_switches / .tmp did. The -t path calls daemon_ctrl
    # stop first, which sources release-lock.sh, and that BLOCKS on
    # `timeout 10 flock 0` (and then a plain `flock 0`) until this daemon has
    # released the lock. The lock is held for the daemon's whole lifetime, so it
    # only comes free once this trap has finished and the process is gone. Even
    # if that ordering were somehow broken, the -t path's own acquire-lock.sh
    # uses `flock -n`, which fails outright rather than racing.
    grep -Ev '^$|^#' $config > $TMPDIR/.config
    config=$TMPDIR/.config
    applyOnPlug=(${applyOnPlug[*]-} ${applyOnBoot[*]-})
    tempLevel=0
    # D2 (rc15): do NOT re-enable charging on exit when the battery is AT/ABOVE the user's limit. On a
    # SIGTERM stop/restart (the exitCode=143 in the logs) the daemon used to enable_charging here, opening
    # an uncapped window until the NEXT daemon's first pause -- a real overshoot at the cap on every
    # restart. (The 'exec accd --init' reload paths REPLACE the process and never run this EXIT trap, so
    # they were never the source.) At/above the cap we leave the switch in its held state so a restart is
    # seamless; below it we resume charging exactly as before. If the cap can't be determined we keep the
    # old behavior (enable). Trade-off: 'acc -D stop' AT the cap leaves the phone paused until replug --
    # the safe direction (never overshoot).
    # rc22: ...and the same applies to a THERMAL pause. Resuming here because the level happens to
    # sit below pause_capacity hands back an uncapped charge on a pack that is over max_temp, with
    # no daemon left to pause it again. See _temp_hold.
    if _ge_pause_cap 2>/dev/null || _temp_hold 2>/dev/null; then :; else [ -f $TMPDIR/.handover ] || apply_on_plug default; enable_charging; fi
    if [[ "$exitCode" = @(1|2|7|127) ]]; then
      . $execDir/logf.sh
      logf --export
      notif "⚠️ Exit $exitCode; log: acc -l tail"
    fi
    cd /
    echo versionCode=$versionCode
    exit $exitCode
  }


  is_charging() {

    local file=
    local value=
    local isCharging=false

    # source config & set discharge polarity
    set_dp
    _resume_check

    if not_charging; then
      unsolicitedResumes=0
      xIdleCount=0   # rc7 (A2): reset the idle-avoidance budget each time charging genuinely stops (new session), so allow_idle_above_pcap users keep it across days without a reboot
      # rc16: charging is NOT happening (paused at limit, idle, or UNPLUGGED). Reset
      # the whole auto-lock campaign so a transient plug/unplug blip is never mistaken
      # for "charging past the limit", and the next real charge starts a clean detect.
      # (Deliberately keeps $TMPDIR/.sw-blacklist so a proven-bad switch stays excluded
      # for the session.)
      rm $TMPDIR/.autolock-tried $TMPDIR/.autolock-count $TMPDIR/.autolock-gaveup \
         $TMPDIR/.lockfail-count $TMPDIR/.breach \
         $TMPDIR/.resumewarned 2>/dev/null || :
    else
      isCharging=true
      # [auto mode] change the charging switch if charging has not been enabled by acc (if behavior repeats 3 times in a row)
      if $chDisabledByAcc && [ -n "${chargingSwitch[0]-}" ] && [[ "${chargingSwitch[*]}" != *\ -- ]] \
        && sleep ${loopDelay[1]} && { ! not_charging || { isCharging=false; false; }; } \
        && [ "${_status-}" != Unknown ]
      then
        if [ $unsolicitedResumes -ge 3 ]; then
          if grep -q "^${chargingSwitch[*]}$" $TMPDIR/ch-switches; then
            sed -i "\|^${chargingSwitch[*]}$|d" $TMPDIR/ch-switches
            echo "${chargingSwitch[*]}" >> $TMPDIR/ch-switches
          fi
          # A cleared switch is what a user sees as "the charge switch is not detected any more",
          # and until now this path left no record at all: no notification, nothing in warnings.log,
          # and the tmpfs blacklist is gone at the next boot. A bundle collected afterwards showed an
          # empty chargingSwitch with nothing to explain it. Say which switch was dropped and why.
          _swText="${chargingSwitch[*]}"
          command -v warn_once_per >/dev/null 2>&1 && warn_once_per swclear-unsolicited 3600             "ACC dropped the charging switch '${_swText% --}': charging carried on 3 times in a row while ACC had it disabled, so it is not holding. ACC will select another one the next time it needs to pause."
          $TMPDIR/acca $config --set charging_switch=
          chargingSwitch=()
          unsolicitedResumes=0
        else
          unsolicitedResumes=$((unsolicitedResumes + 1))
        fi
      fi
      # [auto mode] set charging switch
      #
      # This hunts for a working switch by CUTTING the charge and seeing what stops it. That is the
      # only way to find one, and it has to happen sometime - but it used to happen the moment the
      # phone was plugged in, at any battery level, with nothing configured. A fresh install at 40%
      # with a pause at 80 would stop a healthy charge to discover a switch it has no use for until
      # 80. It is also the entry point for a candidate being left latched off (see the reject arm in
      # cycle_switches).
      #
      # Wait until a cut is nearly needed. probe_due fails OPEN on anything it cannot parse, so no
      # device loses discovery - it only stops the sweep landing on a charge that is nowhere near
      # the limit. The result is persisted, so this still happens exactly once per install.
      if [ -z "${chargingSwitch[0]-}" ] && system_charge_policy_active; then
        warn_once_per ospolicy 86400 "ACC: Android's built-in charge control is active, so automatic switch discovery is paused to avoid two controllers fighting. Turn off the OS charge limit if you want ACC to own the capacity limit; current and voltage caps remain available." || :
      fi
      if [ -z "${chargingSwitch[0]-}" ] && probe_due; then
        # rc24: defensive. set -e is suspended here today because is_charging is called from an if,
        # but that safety belongs to the CALLER; a future plain call would inherit a daemon-killing
        # pair. Two tokens.
        disable_charging || :
        enable_charging || :
      fi
    fi

    # rc5 (#5): coerce a garbage/empty currentWorkaround to the baseline FIRST, then quote both
    # operands. Unquoted + empty made "[ false = ]" a syntax error -> set -e abort (exxit re-enables
    # charging), and a garbage value would re-exec the daemon every loop.
    case ${currentWorkaround-} in true|false) :;; *) currentWorkaround=$currentWorkaround0;; esac
    [ "$currentWorkaround0" = "$currentWorkaround" ] || _reexec --init
    # rc10/rc12: a user-initiated "automatic" reset re-discovers the best switch now, without a
    # manual restart -- write-config drops $dataDir/.rediscover when a non-daemon acc/acca -s blanks
    # the switch. rc12 robustness: clear the marker + the session switch-blacklist (fresh slate),
    # then RE-ARM charging on the known cut nodes -- otherwise the just-blanked switch's leftover cut
    # makes the daemon read "already not charging", so it sees no cut-need and never re-detects.
    # Then self-init to re-pick + lock. (Re-arm runs ONLY on an explicit user reset.)
    [ -f $dataDir/.rediscover ] && {
      rm -f $dataDir/.rediscover $TMPDIR/.sw-blacklist 2>/dev/null || :
      for _en in /sys/class/power_supply/*/charging_enabled /sys/class/power_supply/*/battery_charging_enabled /sys/class/power_supply/*/charge_enabled; do [ -w "$_en" ] && { _wlog "exit $_en <- 1" 2>/dev/null; echo 1 > "$_en" 2>/dev/null; } || :; done
      for _di in /sys/class/power_supply/*/input_suspend /sys/class/power_supply/*/charge_disable /sys/class/power_supply/*/batt_slate_mode /sys/class/power_supply/*/op_disable_charge; do [ -w "$_di" ] && { _wlog "exit $_di <- 0" 2>/dev/null; echo 0 > "$_di" 2>/dev/null; } || :; done
      unset _en _di 2>/dev/null || :
      _reexec --init
    }
    (set +eu; eval '${loopCmd-}') || :

    # N1: coerce temperature[]/capacity[] to safe numeric defaults EACH loop. The daemon re-sources
    # $config RAW, so a hand-edited / partially-written / corrupt value would otherwise make a
    # downstream "$(( N * 10 ))" or "[ -ge N ]" abort the loop under set -eu and DROP the limit.
    # write-config sanitizes on WRITE; this guards the READ side for every arithmetic site below.
    case "${temperature[0]-}" in ''|*[!0-9]*) temperature[0]=45;; esac
    case "${temperature[1]-}" in ''|*[!0-9]*) temperature[1]=50;; esac
    case "${temperature[2]-}" in ''|*[!0-9]*) temperature[2]=40;; esac
    case "${temperature[3]-}" in ''|*[!0-9]*) temperature[3]=55;; esac
    case "${capacity[0]-}" in ''|*[!0-9]*) capacity[0]=5;; esac
    case "${capacity[1]-}" in ''|*[!0-9]*) capacity[1]=101;; esac
    case "${capacity[2]-}" in ''|*[!0-9]*) capacity[2]=70;; esac
    case "${capacity[3]-}" in ''|*[!0-9]*) capacity[3]=80;; esac

    # rc21: the rc20-alpha4 pump-cap warning and its opt-in veto were REMOVED.
    # They rested on one premise - that a max_charging_current of 3000-5499 mA
    # blocks a phone's charge pump and drops it to the buck path - and that
    # premise had exactly one source: a "the original ACC is faster" report from
    # a Redmi Note 9S. That report is now fully explained and the cap was never
    # the cause. Its logs show first a 5V/1.6A USB_DCP brick (8W into an 18W
    # phone, so no build could fast charge), and later ACC writing
    # constant_charge_current <- 500000 from a wrongly captured "default". The
    # Note 9S has no charge pump at all, so 4350 mA is near its ceiling, not
    # below a pump's draw. Nobody has ever observed the phenomenon this guarded
    # against, and the check told that same user his correct setting was wrong.
    # An unverified heuristic that misinforms people about their own hardware is
    # worse than no heuristic. The fast-charge cooldown guard (fast_session) is
    # unaffected and stays: it has two independent field confirmations.

    # shutdown if battery temp >= shutdown_temp (shared with the firmware-limit branch)
    _temp_shutdown_check

    [ -z "${cooldownCurrent-}" ] || {
      # N1: coerce cooldown(=[0])/resume(=[2]) temps so a corrupt/hand-edited value can't abort
      # the loop under set -eu (same hardening as the shutdown-temp read above).
      _ct0=${temperature[0]}; case "$_ct0" in ''|*[!0-9]*) _ct0=45;; esac
      _rt2=${temperature[2]}; case "$_rt2" in ''|*[!0-9]*) _rt2=40;; esac
      if [ $(temp_now) -le $(( _rt2 * 10 )) ] && ! _ge_cooldown_cap; then
        restrictCurr=false
      fi
      if _ge_cooldown_cap || [ $(temp_now) -ge $(( _ct0 * 10 )) ] \
        || { ! $isCharging && [ $(temp_now) -ge $(( _rt2 * 10 )) ]; }
      then
        restrictCurr=true
      fi
    }

    if $isCharging; then

      if [ -f $TMPDIR/.mcc-read ]; then
        # set charging current control files, as needed
        if [ -n "${maxChargingCurrent[0]-}" ] \
          && { [ -z "${maxChargingCurrent[1]-}" ] || [[ "${maxChargingCurrent[1]-}" = -* ]]; } \
          && grep -q / $TMPDIR/ch-curr-ctrl-files 2>/dev/null
        then
          set_ch_curr ${maxChargingCurrent[0]} || :
          . $execDir/write-config.sh own:mcc || :
        fi
      else
        # parse charging current ctrl files
        . $execDir/read-ch-curr-ctrl-files-p2.sh
      fi

       # set charging voltage control files, as needed
      if [ -n "${maxChargingVoltage[0]-}" ] \
        && { [ -z "${maxChargingVoltage[1]-}" ] || [[ "${maxChargingVoltage[1]-}" = -* ]]; } \
        && [ -f $TMPDIR/.mcv-read ]
      then
        set_ch_volt ${maxChargingVoltage[0]} || :
        . $execDir/write-config.sh own:mcv || :
      fi

      $cooldown || {
        resetBattStatsOnUnplug=true
        if $resetBattStatsOnPlug && ${resetBattStats[2]:-false}; then
          sleep ${loopDelay[0]}
          not_charging || {
            resetbs
            resetBattStatsOnPlug=false
          } 2>/dev/null
        fi
      }

      if $restrictCurr && [ -n "${cooldownCurrent-}" ]; then
        $cooldown || (set_ch_curr ${cooldownCurrent:--} || :)
        (maxChargingCurrent=(); apply_on_plug)
      else
        [ -n "${maxChargingCurrent[0]-}" ] || [ -f $TMPDIR/.mcc-settling ] || (_accdRelease=true; set_ch_curr - || :)
        apply_on_plug
      fi

      set_ch_volt ${maxChargingVoltage[0]:--}
      { $restrictCurr && [[ .${cooldownCurrent-} = .*% ]]; } || set_temp_level
      shutdownWarnings=true
      # rebootResume loop-guard (rc15): charging is being applied here = a healthy resume, so reset
      # the reboot-attempt counter. A genuine one-off reboot-to-resume is never penalized.
      [ ! -f "$dataDir/.reboot-resume-count" ] || rm -f "$dataDir/.reboot-resume-count" 2>/dev/null || :

    else

      if $rebootResume && present && _le_resume_cap && [ $(temp_now) -lt $(( ${temperature[1]} * 10 )) ]; then
        # LOOP-GUARD (rc15): only reboot if we haven't already burned our attempts -- a resume that
        # never works must not reboot the phone forever. After the cap, warn instead of rebooting.
        if _reboot_resume_allowed; then
          notif "⚠️ System will reboot in 60 seconds to re-enable charging! Run \"accd.\" to abort." || :
          sleep 60
          ! not_charging || ! present || {
            /system/bin/reboot || reboot
          }
        else
          warn_once_per reboot-resume-giveup 3600 "⚠️ ACC: charging still won't resume after repeated reboots; not rebooting again. Unplug + replug the cable, or check your charging switch in AccA." || :
        fi
      fi

      $cooldown || {
        resetBattStatsOnPlug=true
        if $resetBattStatsOnUnplug && ${resetBattStats[1]:-false}; then
          sleep ${loopDelay[1]}
          ! not_charging Discharging || {
            resetbs
            resetBattStatsOnUnplug=false
          } 2>/dev/null
        fi
      }
    fi

    mask_capacity

    set +u
    # $isCharging FIRST, and it is not a style preference - it is the whole cost of this feature.
    #
    # The probe is `dumpsys activity top`, which on a Mi A3 measures ~150ms and 235KB of output for
    # ONE call. It used to run on every daemon pass regardless of whether a charger was attached,
    # and pause_now cannot do anything without one, so an unplugged phone paid the full cost for an
    # answer it could never act on. Measured unplugged, screen off, 120s windows: 55-56 CPU ticks
    # with idleApps empty against 65-70 with it set, about 21% more idle CPU for nothing.
    #
    # Empty idleApps was always free - the [ -n ] short-circuits before the dumpsys - so this only
    # ever cost the users who turned the feature on, which is exactly the wrong way round.
    $isCharging && idle_apps_check || :
    _enc=$(cat /dev/encore_mode 2>/dev/null || cat /data/adb/.config/encore/current_profile 2>/dev/null || print 0)
    case ${_enc:-0} in *[!0-9]*|'') _enc=0;; esac   # rc5 (#11): coerce non-numeric encore profile -> no "-ne" abort
    [ $_enc -ne 1 ] || pause_now
    set -u

    $isCharging && return 0 || return 1
  }


  # rc15 FLIGHT RECORDER: one compact state sample per loop into a ring-buffered log. This piggybacks
  # the loop the daemon ALREADY runs every ~9s (no new wakeup, no extra battery drain) so it captures
  # the full charge-control timeline -- including an overnight overcharge -- for acc-diag to bundle and
  # the user to share. Pure logging, fully guarded (|| :), can NEVER affect charging. Trims itself to
  # ~1500 lines. Fields: epoch,cap,cur_raw,status,online,present,cutByAcc,tag,vbus,icl,supply
  #
  # rc22: vbus, icl and the supply type were added because a field report could not be settled
  # without them. A curtana owner reported fast charge gone - 4.83V/5.84W until a physical replug
  # restored 8.66V/15.3W - which is a negotiated contract collapsing to 5V. The diagnostic bundle
  # could not show when it collapsed or what ACC did around it, so the cause stayed a hypothesis.
  # These three fields make the next such report answerable from the log alone: the moment vbus
  # drops from 9V to 5V is visible, and every ACC write is timestamped in the ledger beside it.
  flight_rec(){
    # THE LOG DIRECTORY HAS TO BE ENSURED SOMEWHERE THE BOOT PATH REACHES.
    #
    # mkdir -p $dataDir/logs runs only under _INIT, which is set by the -i flag - and that block
    # ends with `exec $0 $args`, re-execing WITHOUT -i, so the daemon proper never runs it.
    # service.sh, the boot path, passes no -i either. A boot with $dataDir/logs missing therefore
    # never recreates it, and every write below is `>> ... 2>/dev/null || :`, so the flight
    # recorder dies silently and permanently: no heartbeat, no charge-decision history, no
    # shutdown trace, and nothing anywhere says so. This is the one log the project treats as the
    # honest signal of a live daemon, and every liveness check in the suites reads it.
    #
    # Reproduced on a Mi A3: remove the directory and start via service.sh and it stays absent;
    # start via `accd --init` and it appears.
    #
    # The directory itself is ensured once in ctrl_charging, before the loop - see the note there
    # for why doing it here was not enough.
    # The cheap check, every loop: is the published cache there at all? `[ -s ]` is a shell builtin,
    # so this costs no fork and can run at loop rate -- unlike the grep-based full check, which
    # cannot (rc19 removed the per-loop stat calls because they cost 26% of a core at idle).
    #
    # It has to be at loop rate. The thorough check rides the 40-loop trim tick, and unplugged the
    # loop naps 120s, so that tick is roughly 80 MINUTES apart -- uselessly slow for the common case
    # of the file being gone outright, and slowest exactly when the phone is idle and a front end is
    # most likely to be the only thing asking.
    [ -s $TMPDIR/.batt-interface.sh ] \
      || { command -v _cache_republish >/dev/null 2>&1 && _cache_republish >/dev/null 2>&1; } || :
    # The three contract fields. `read` is a shell builtin, so this is three redirections and NO
    # fork - the discipline rc19 established when per-loop stat calls cost 26% of a core at idle.
    # The paths were resolved once at init precisely so this could stay fork-free.
    #
    # These reads are what make the detector below work at all. Until now the init scan resolved
    # _psVolt/_psIcl/_psType and nothing ever read them, this printf wrote 8 fields while the comment
    # above advertised vbus/icl/supply, and the collapse detector tested _ft and _fv which no line in
    # install/ ever assigned - so `case "${_ft:-}"` always fell through to `*) _lowV=0` and it could
    # not fire on any device. The rc22 change was three halves that never met.
    _fv=; _fi=; _ft=; _fq=
    [ -n "${_psVolt:-}" ] && { read _fv < "$_psVolt" 2>/dev/null || :; }
    [ -n "${_psIcl:-}" ]  && { read _fi < "$_psIcl"  2>/dev/null || :; }
    [ -n "${_psType:-}" ] && { read _ft < "$_psType" 2>/dev/null || :; }
    # FIELD 12: the RAW temperature reading.
    #
    # Two field reports arrived on the same day about temperature - "47C and shutdown_temp 45 did
    # not fire" and a thermal-looking current collapse - and NEITHER could be answered, because
    # this recorder carried level, current, status, vbus, icl and supply type but no temperature at
    # all. The only temperature in a bundle is the single instant the collector ran, and by then
    # both phones had cooled: one read 39.1C against a 45C cutoff, which is simply correct
    # behaviour and tells you nothing about what happened an hour earlier. With no history there is
    # no way to separate "the cutoff is broken" from "the pack was never that hot", and the pack
    # temperature is the one number a thermal complaint turns on.
    #
    # RAW, not normalised: it is what the kernel said, it needs no unit decision at loop rate, and
    # tempFactor is already in the config beside it for anyone reading the pair back. `read` is a
    # builtin, so this adds a redirection and NO fork - the rc19 discipline that removed per-loop
    # stat calls after they cost 26% of a core at idle.
    #
    # APPENDED, never inserted: every existing reader indexes fields 1-11 positionally.
    #
    # Fields 13-15 are the pause_capacity, max_temp and shutdown_temp IN FORCE for this line. The
    # diag used to judge the whole window against the config at collection time, so a Galaxy S7
    # that charged to 75% under an 80% limit on Monday was reported as "the limit did not hold" on
    # Tuesday, after the user lowered it to 60%. Shell variables, no fork.
    [ -n "${temp:-}" ] && { read _fq < "$temp" 2>/dev/null || :; }
    _fm=; { read -r _fx; read -r _fx; read -r _fx _fx _fm _fx; } < /proc/timer_list 2>/dev/null || :
    case "${_fm:-x}" in *[!0-9]*) _fm=;; *) [ ${#_fm} -gt 9 ] && _fm=${_fm%?????????} || _fm=0;; esac
    # Fields 17-19 preserve raw gauge evidence at existing wakes, without choosing a counter source.
    local _fbc= _fbv= _fba= _fbk= _fbraw=
    if [ -n "${battCapacity:-}" ]; then
      { while IFS== read -r _fbk _fbraw; do
        case "$_fbk" in POWER_SUPPLY_CHARGE_COUNTER) _fbc=$_fbraw;; POWER_SUPPLY_VOLTAGE_NOW) _fbv=$_fbraw;; esac
      done < "${battCapacity%capacity}uevent"; } 2>/dev/null || :
      { read -r _fba < "${battCapacity%capacity}charge_counter"; } 2>/dev/null || :
    fi
    { printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' "$(date +%s 2>/dev/null)" "$(batt_cap 2>/dev/null)" \
        "$(cat "$currFile" 2>/dev/null)" "$(read_status 2>/dev/null)" \
        "$(online 2>/dev/null && echo 1 || echo 0)" "$(present 2>/dev/null && echo 1 || echo 0)" \
        "${chDisabledByAcc:-?}" "${1:-loop}" \
        "${_fv:-}" "${_fi:-}" "${_ft:-}" "${_fq:-}" \
        "${capacity[3]:-}" "${temperature[1]:-}" "${temperature[3]:-}" "${_fm:-}" \
        "$_fbc" "$_fbv" "$_fba" >> "$dataDir/logs/flight.log"; } 2>/dev/null || :
    # rc22: name a collapsed fast-charge contract when it happens.
    #
    # The curtana report is a charger that advertises HVDCP or PD sitting at 5V, delivering ~5.8W
    # where a replug restores 15.3W. That is a negotiated contract that dropped and did not come
    # back. It is invisible in every diagnostic today: the phone still says Charging, the switch is
    # untouched, and the only symptom is a number the owner has to notice themselves.
    #
    # This REPORTS, it does not act. The obvious response - re-run source detection - is the very
    # thing that can collapse an HVDCP handshake, which is how bug 20 kept a phone at 0 mA for
    # minutes. Acting here would risk causing the failure it is meant to catch. So it writes one
    # line, once per collapse, and leaves recovery to the user's replug.
    #
    # Requires TEN consecutive loops. A contract legitimately sits at 5V during negotiation, on a
    # weak source, and while the pack is nearly full, so a single sample means nothing.
    case "${_ft:-}" in
      *HVDCP*|*PD*|*QC*)
        if [ -n "${_fv:-}" ] && [ "$(_mv "${_fv:-0}")" -gt 0 ] 2>/dev/null && [ "$(_mv "${_fv:-0}")" -lt "${hvPeakMaxMv:-5500}" ] 2>/dev/null            && [ "$(read_status 2>/dev/null)" = Charging ]; then
          _lowV=$(( ${_lowV:-0} + 1 ))
          if [ "$_lowV" -eq 10 ]; then
            _wlog "contract collapsed: $_ft advertised, vbus $(( ${_fv:-0} / 1000 ))mV for 10 loops. A replug usually restores it. ACC is NOT re-negotiating: forcing detection is what collapses these."
          fi
        else
          _lowV=0
        fi
        ;;
      *) _lowV=0;;
    esac

    _frc=$(( ${_frc:-0} + 1 ))
    if [ "$_frc" -ge 40 ] 2>/dev/null; then
      _frc=0
      tail -n 1500 "$dataDir/logs/flight.log" > "$dataDir/logs/flight.log.t" 2>/dev/null         && mv -f "$dataDir/logs/flight.log.t" "$dataDir/logs/flight.log" 2>/dev/null || :
      # The thorough check, for a cache that exists but is INCOMPLETE -- the shape sdp() leaves when
      # it appends _DPOL to a file that was truncated, giving a non-empty cache with no gauge and no
      # current node. Detecting that needs greps, so it rides the trim tick rather than every loop.
      command -v _cache_republish >/dev/null 2>&1 && _cache_republish >/dev/null 2>&1 || :
    fi
  }

  amp_recheck() {
    local f i
    # An EXPLICIT ampFactor is the user's, and rc25 stopped rewriting it -- rc24 used to overwrite
    # config.txt from a live reading. Keep it that way, but do not stay silent when the hardware
    # contradicts it by a factor of 1000: every current-based decision is then off by that much.
    case "${ampFactor:-}" in
      1000000) return 0;;
      1000)
        f=$(ampFactor= ampFactor_= current_factor)
        [ "$f" = 1000000 ] && [ "$ampFactor" = 1000 ] || return 0
        for i in 1 2; do [ "$(ampFactor= ampFactor_= current_factor)" = "$f" ] || return 0; done
        command -v warn_once_per >/dev/null 2>&1 && warn_once_per ampfactor 86400           "config has ampFactor=$ampFactor but this phone's sensors read $f. ACC is honouring your setting; clear it with 'acc -s amp_factor=' to let ACC detect the unit."
        return 0;;
    esac
    [ "${ampFactor_:-}" != 1000000 ] || return 0
    f=$(current_factor)
    [ -n "$f" ] && [ "$f" != "${ampFactor_:-}" ] || return 0
    for i in 1 2; do [ "$(current_factor)" = "$f" ] || return 0; done
    ampFactor_=$f
    _cache_write || :
  }


  ctrl_charging() {

    while :; do

      amp_recheck || :

      # publish the state export (subsystem A) -- best-effort, never blocks the loop
      #
      # rc21: this ran unconditionally every loop. The export is AccA's UI feed, not a safety
      # function, and rebuilding the whole snapshot forever cost 1673 of ACC's 2428 forks/min
      # at idle on a Mi A3 (69% of them; ~52% of one core, screen off, nothing happening).
      # Publish straight away whenever anything the app actually shows has moved -- battery
      # level or charging status -- and otherwise at most every 30s, so the file can never sit
      # stale for long. Both probes are `read` builtins with a redirect: no fork is spent
      # deciding not to fork, which is the whole point. $SECONDS is a shell builtin too.
      _wsLvl=; _wsSt=
      read -r _wsLvl < /sys/class/power_supply/battery/capacity 2>/dev/null || :
      read -r _wsSt  < /sys/class/power_supply/battery/status   2>/dev/null || :
      # A change-triggered publish alone is not enough: `status` flaps between Charging/Idle/
      # Discharging as the current fluctuates, so the key changed on nearly every loop and the
      # throttle barely bit (profiled: the export still ran 7-9x per 20s, not once per 30s).
      # Keep the immediate publish for responsiveness, but never more often than _wsMin seconds
      # apart, so a flapping value cannot cost more than that. The 30s ceiling still bounds
      # staleness when nothing changes at all.
      # The ceiling is now uiRefresh (default 30, unchanged behaviour). It bounds ONLY the idle
      # heartbeat: the second branch below still publishes a level/status change within 5s at any
      # setting, so nothing a user waits on gets slower. state.json is display-only -- no charging
      # decision reads it and acc -i / acc -j build fresh -- so this cannot affect control.
      #
      # RE-MEASURED, and the publish is no longer the dominant cost the older note claimed.
      #
      # That note quoted 30s = 3937ms/min, 60s = 2946, 120s = 2394, off = ~2000 on an A3. Those
      # deltas do not reproduce. The first re-run did not either, and for an instructive reason:
      # on a phone that deep-sleeps, cost-per-wall-minute is not a property of the setting at all.
      # The A3 ran an identical `sleep 240` in 496s of wall in one arm and 586s in another, so the
      # arm that slept least looked most expensive, and the run reported that publishing LESS cost
      # 44% MORE. Holding a partial wakelock fixes it: every arm then spends the same fraction of
      # the window awake and only the setting differs.
      #
      # Pinned that way, with a repeated 60s control arm to establish the noise floor (0.5% on a
      # Pixel 6a, 1.4% on an A3), per minute of awake time:
      #   Pixel 6a:  60s = 3334/3350,  120s = 3190 (-4%),  off = 2746 (-18%)
      #   Mi A3:     60s = 5980/5896,  120s = 6093 (nil),  off = 5661 (-5%)
      # So off is the only setting that reliably buys anything, 120s is worth little to nothing,
      # and most of the daemon's idle cost is now the loop itself rather than the publish. Raising
      # this is still free in correctness terms -- state.json is display-only -- but it is not the
      # lever it used to be, and the settings labels no longer promise a fraction it cannot deliver.
      _uiR=${uiRefresh:-0}
      case $_uiR in ""|*[!0-9]*) _uiR=0;; esac
      if { [ "$_uiR" != 0 ] && [ $(( SECONDS - ${_wsAt:-0} )) -ge "$_uiR" ]; } \
      || { [ "$_wsLvl|$_wsSt" != "${_wsLast-}" ] && [ $(( SECONDS - ${_wsAt:-0} )) -ge 5 ]; }; then
        _wsLast="$_wsLvl|$_wsSt"
        _wsAt=$SECONDS
        write_state || :
      fi
      flight_rec || :
      _wl_sync
      _fs_watch

      # Trim the daemon log. This used to live at the end of is_charging(), which
      # meant it never ran on a native-firmware-limit phone: that branch continues
      # before is_charging() is called. The daemon `exec >> $log 2>&1` for its whole
      # life, so on Pixel/Tensor the log grew without bound in tmpfs - RAM that is
      # never given back until reboot. Here it runs once per loop on every phone,
      # which is exactly the cadence it had before for the generic path.
      [ "$(du -k $log 2>/dev/null | cut -f 1)" -lt 256 ] 2>/dev/null || true > $log

      # rc24: plug-transition trackers. Two of them, on purpose (rc24, B1 follow-up): a single
      # online-derived edge let generic_rearm miss an input-cut replug (B1 itself), but collapsing
      # it onto present() the other way narrows native_unlatch's window instead -- a loop that saw
      # present=1/online=0 already counts as "was", so a later online 0->1 flip stops looking fresh
      # even though the Tensor firmware needs exactly that transition to know a real replug just
      # happened. So: freshPlug (present-derived) drives generic_rearm and the aim-high path, and
      # freshPlugOnline (online-derived, rc23's original edge) drives native_unlatch alone. Each
      # variable is named for the signal it actually reads.
      freshPlug=false
      if present; then $wasPresent || freshPlug=true; wasPresent=true; else wasPresent=false; fi
      freshPlugOnline=false
      if online; then $wasOnline || freshPlugOnline=true; wasOnline=true; else wasOnline=false; fi

      # THE HIGH-VOLTAGE CONTRACT LATCH.
      #
      # rekick_usb must not renegotiate a live QC/PD contract, and asking "is the supply above 6V
      # right now" is not a sound way to know one exists: a high-voltage supply SAGS UNDER LOAD.
      # Measured on a Mi A3, a QC3 contract delivering ~2A read 6433-6712mV - brushing the
      # threshold - and the moment it dipped below, the guard permitted a re-kick that made the
      # drop permanent. A contract is a property of the PLUG, not of the current millisecond.
      #
      # So: clear the latch when the cable comes out, set it whenever a high voltage is seen while
      # plugged. Once set it stays set for that plug, and a sag cannot open the door. A supply that
      # is genuinely 5V-only never sets it, so a stalled charger is still repairable.
      # A MISSED UNPLUG. Every clear below is conditioned on a pass that OBSERVES `! present`, and
      # that assumption does not hold: measured on a Mi A3, screen off, the daemon logged
      # present=1 at t, slept, and logged present=1 again 93s later - with the cable physically
      # out for most of that window. sysfs read present=0 the whole time and the suite waiting on
      # it passed its "no cable" preflight; the daemon simply never got a pass while it was out.
      # No pass, no clear, so .hvcontract and .hvpeak from the PREVIOUS plug were still standing on
      # the NEW one. A stale contract latch suppresses the re-kick that a genuinely collapsed
      # supply needs, which is the precise failure the latch was added to prevent.
      #
      # So treat a wall-clock gap far larger than any nap this daemon asks for as "plug continuity
      # unknown" and drop the per-plug markers. This is safe to do on a false positive because the
      # latch WRITER above re-derives .hvcontract from real_type every plugged pass: a live QC/PD
      # contract re-latches on the very next loop, so nothing here can open a re-kick against one.
      _pgNow=$(date +%s 2>/dev/null || echo 0)
      case ${_pgLast:-} in ''|*[!0-9]*) _pgLast=$_pgNow;; esac
      # ...but a SWEEP is an explained gap, not an unknown one. cycle_switches_off budgets 120s and
      # its honest ceiling is ~164s, so every ordinary discovery pass tripped the test above and
      # dropped markers on a plug that never moved. .hvkicked and .hvrecover are the re-kick budget;
      # clearing them mid-plug lets an APSD fire against a live QC/PD contract, which is the 9V ->
      # 4.4V drop this release exists to end. cycle_switches stamps $TMPDIR/.sw-at on entry, so a
      # sweep that STARTED inside this gap accounts for it. Read then removed, so one sweep excuses
      # one gap and a real cable event in the next window is still caught.
      _pgSw=$(cat $TMPDIR/.sw-at 2>/dev/null || echo 0)
      case ${_pgSw:-x} in ''|*[!0-9]*) _pgSw=0;; esac
      rm -f $TMPDIR/.sw-at 2>/dev/null || :
      if [ "$_pgNow" -gt 0 ] 2>/dev/null && present 2>/dev/null          && [ "$_pgSw" -lt "$_pgLast" ] 2>/dev/null          && [ $(( _pgNow - _pgLast )) -gt ${plugGapMax:-60} ] 2>/dev/null; then
        rm -f $TMPDIR/.hvcontract $TMPDIR/.hvpeak $TMPDIR/.hvkicked $TMPDIR/.hvaim               $TMPDIR/.hvfloor $TMPDIR/.hvlost $TMPDIR/.hvrecover $TMPDIR/.hvzero 2>/dev/null || :
      fi
      _pgLast=$_pgNow

      if ! present 2>/dev/null; then
        rm -f $TMPDIR/.hvcontract $TMPDIR/.cdthr-bad $TMPDIR/.mcwr-* 2>/dev/null || :
        [ "${_hrPlug-}" = 0 ] || { _cdthr_release; _hrPlug=0; _cdthr_preset || :; }
        # rc23e: the collapse-recovery budget is per PLUG, exactly like the latch it relieves. Cleared
        # here so a genuine collapse on a later plug can still be repaired, and so the zero-run counter
        # never carries across a cable event.
        rm -f $TMPDIR/.hvrecover $TMPDIR/.hvzero 2>/dev/null || :
        # rc23f: the stalled-supply aim is per PLUG too. .hvaim is its once-per-plug marker and
        # .hvfloor its consecutive-floor counter; both must go with the cable or a phone gets exactly
        # one repair attempt for the rest of the boot, which is the defect this pair exists to fix.
        rm -f $TMPDIR/.hvaim $TMPDIR/.hvfloor $TMPDIR/.hvlost $TMPDIR/.hvpeak $TMPDIR/.hvkicked 2>/dev/null || :
        # rc23e: give the polarity learn one fresh chance per cable event. .dpol_unstable is set after
        # two sign flips and read by set_dp as an unconditional `return 0`, so once set it froze _DPOL
        # for the rest of the boot -- and nothing under install/ ever removed it. A phone that latched a
        # WRONG sign was then stuck with it, and its charge/discharge verdict fell entirely to the
        # kernel-status tie-break, which is the single signal the pause/resume stall turned on.
        # Same lifetime as .hvcontract above, for the same reason: a real cable removal is the one
        # moment a re-learn is both safe and warranted. It cannot thrash - the two-flip counter has to
        # be earned again from scratch, so at worst this costs one re-learn per plug.
        rm -f $TMPDIR/.dpol_unstable $TMPDIR/.idle-pass-done 2>/dev/null || :
        # A REAL cable removal, observed by this daemon. freshPlug alone is not that: it is driven
        # by `online`, and an input-cut switch (input_suspend, current_max 0) drives online to 0
        # while the cable is still attached - which ACC's own code documents in three places. So on
        # every resume from a capacity pause, online goes 0->1 and freshPlug becomes true mid-plug.
        # Gating the aim-high block on freshPlug alone therefore re-ran charger re-detection on a
        # LIVE contract at every pause/resume cycle, on exactly the phones that use an input-cut
        # switch. present() is the physical fact and is what re-arms it.
        sawUnplug=true
      else
        [ "${_hrPlug-}" = 1 ] || { _hrPlug=1; _cdthr_preset || :; }
        _hvv=
        { read -r _hvv < usb/voltage_now; } 2>/dev/null || :
        case "${_hvv:-x}" in
          ''|x|*[!0-9]*) : ;;
          *) # rc24 CONTRACT POLICY. Two changes, both about never renegotiating a contract we
             # already won.
             #
             # 6.5V, not 6.0V. A QC3 contract under ~2A load was measured at 6433-6712mV on a Mi A3,
             # so 6.0V sits inside the operating band of a HEALTHY supply. The latch must be set by
             # a voltage no 5V supply can reach, and read as "we have one" ever after.
             #
             # And the PEAK for this plug is recorded, because that is what decides whether a kick
             # is ever allowed: a plug that has been high once is a negotiated plug forever, however
             # far it later sags.
             # Normalise FIRST, store mV, compare mV. The raw node is microvolts on one of the two
             # test phones and millivolts on the other.
             _hvmv=$(_mv "$_hvv") || _hvmv=
             _hvp=$(cat $TMPDIR/.hvpeak 2>/dev/null || echo 0)
             case "${_hvp:-x}" in ''|*[!0-9]*) _hvp=0;; esac
             [ -z "$_hvmv" ] || [ "$_hvmv" -le "$_hvp" ] 2>/dev/null || echo "$_hvmv" > $TMPDIR/.hvpeak 2>/dev/null || :
             if [ -n "$_hvmv" ] && [ "$_hvmv" -ge "${hvLatchMv:-6500}" ] 2>/dev/null; then
               [ -f $TMPDIR/.hvcontract ] || true > $TMPDIR/.hvcontract 2>/dev/null || :
             fi
             # A high-voltage charger TYPE is a contract too, whatever this millisecond reads. A
             # labelled HVDCP_3 sitting at 4.5-5.5V with current flowing is a working supply in a
             # low-voltage phase, not a dead one: latch it and leave it alone.
             _hvt=$(_usb_type) || _hvt=
             case "$_hvt" in
               *HVDCP*|*PD*|*QC*|*hvdcp*|*pd*) [ -f $TMPDIR/.hvcontract ] || true > $TMPDIR/.hvcontract 2>/dev/null || :;;
             esac ;;
        esac

        # rc23e: ONE way back from a contract that has actually COLLAPSED, without unplugging.
        #
        # The latch above is right and stays: a high-voltage supply SAGS under load (a QC3 contract
        # measured 6433-6712mV on a Mi A3 while delivering ~2A), and an instantaneous voltage check
        # let one re-kick through that dropped it to 4860mV/400mA permanently. rekick_usb refusing
        # while the latch is set is what prevents that.
        #
        # But the latch clears only on a real unplug, so it also blocks the ICL restore after a
        # GENUINE collapse. Measured on laurus, twice, and it invalidated two whole plugged rounds:
        #     present=1 online=1 ceiling=1400000  input_current_now=5353  pack +516968 (discharging)
        # The same phone on the same cable pulled 2.89A the moment the ceilings were written back by
        # hand, so the supply was fine and ACC simply had no path back. A switch sweep cutting input
        # nodes is enough to trigger it, which is why it kept happening mid-round.
        #
        # CURRENT is what separates the two, not voltage. A sag is CAUSED by amps being drawn, so it
        # can never look like this; a collapse delivers nothing while still claiming present and
        # online. Require the input to be near zero AND the pack not to be charging, for several
        # CONSECUTIVE passes, then allow exactly one recovery per plug. .hvrecover is the once-per-plug
        # marker and is cleared beside .hvcontract on unplug.
        # THREE exclusions, and each one is load-bearing:
        #
        #   ! chDisabledByAcc  - ACC's own capacity pause produces the IDENTICAL signature: present=1,
        #     online=1, input near zero, pack not charging. Without this, a perfectly normal pause
        #     clears .hvcontract after 5 passes and re-opens the 9V -> 4860mV/400mA re-kick the latch
        #     exists to prevent. This is the difference between repairing a dead supply and breaking a
        #     live one.
        #   ! _ge_pause_cap    - a firmware-limit phone held at its limit has its input votes zeroed by
        #     the firmware, not by ACC, so chDisabledByAcc is false there. Below the pause level there
        #     is nothing legitimate holding the input down.
        #   no is_charging() - it can probe switches and apply policy. Read-only
        #     battery evidence must confirm draining before attempting recovery.
        #     OP611FL1 reports zero USB current while charging at 2.6 A; the input
        #     node alone cannot establish that the supply collapsed.
        #   ! _iclHeld         - a FIRMWARE thermal hold produces the same signature as the two
        #     exclusions above and is caught by neither. chDisabledByAcc is false (ACC did not
        #     pause), and _ge_pause_cap is false whenever the hold lands BELOW the pause level,
        #     which is where a thermal hold usually lands. The input goes to ~0 with present and
        #     online both still 1, so after 5 passes this branch spent the once-per-plug
        #     .hvrecover budget and wrote 5000000 into the very votes the firmware had zeroed --
        #     leaving a genuine collapse later on that same plug unrepairable. _iclHeld is the
        #     hold read off the vote, which is what native_icl_hold already decides every pass,
        #     so this reuses that verdict rather than inventing a second thermal detector. Unset
        #     on a non-native phone, where ${_iclHeld:-0} is 0 and nothing here changes.
        if [ ! -f $TMPDIR/.hvrecover ] && ! ${chDisabledByAcc:-false} \
           && [ "${_iclHeld:-0}" != 1 ] \
           && ! _ge_pause_cap 2>/dev/null && online 2>/dev/null && ! _wl_only; then
          # Whichever node this kernel has, in mA.
          _hvin=$(_iin_ma) || _hvin=
          if [ -n "$_hvin" ] && [ "$_hvin" -le "${hvDeadMa:-50}" ] 2>/dev/null \
            && [ "$(_se_pack_flow)" = drain ]; then
            _hvz=$(cat $TMPDIR/.hvzero 2>/dev/null || echo 0)
            case "${_hvz:-x}" in ''|*[!0-9]*) _hvz=0;; esac
            _hvz=$(( _hvz + 1 ))
            echo $_hvz > $TMPDIR/.hvzero 2>/dev/null || :
            if [ "$_hvz" -ge ${hvZeroPasses:-5} ] 2>/dev/null; then
              # rc24 CONTRACT POLICY: detect, LIFT, never re-negotiate. This used to clear
              # .hvcontract and open the door to an apsd_rerun, and an APSD on a live QC plug is
              # exactly what takes a Mi A3 from 9V to 4.4V - the outage this release exists to end.
              # A collapsed input is repaired by raising the input CURRENT limit, which cannot
              # disturb the voltage contract. .hvrecover stays as the once-per-plug marker for the
              # lift so it cannot loop.
              [ -f $TMPDIR/.hvrecover ] || {
                true > $TMPDIR/.hvrecover 2>/dev/null || :
                rm -f $TMPDIR/.hvzero 2>/dev/null || :
                command -v _wlog >/dev/null 2>&1 \
                  && _wlog "input collapsed (${_hvin}mA in for ${_hvz} passes) - lifting the input current limit; the voltage contract is left alone" || :
                _hv_lift || :
              }
            fi
          else
            rm -f $TMPDIR/.hvzero 2>/dev/null || :
          fi
        else
          # Pauses, policy holds and offline intervals break a consecutive streak.
          rm -f $TMPDIR/.hvzero 2>/dev/null || :
        fi
      fi
      # THE LATCH MUST ALSO BE RELEASABLE BY A SUSTAINED COLLAPSE.
      #
      # Replaying the Pixel 9a's own flight records through the gate showed the fix as first written
      # would NEVER have fired on the bug it was written for: 28 of the 39 records after the plug were
      # blocked by .hvcontract. The very first reading was 8850mV, which latches the contract, and the
      # latch clears only on a physical unplug - so on a charger that collapses seconds after plugging
      # in, the latch is set by one transient blip and blocks the repair for the entire plug.
      #
      # .hvcontract means "a contract was WON". A sustained run below 6V while the cable is in means
      # it has since been LOST. Clearing it (rather than bypassing it) keeps rekick_usb and every
      # other consumer looking at one consistent world, and makes this the voltage-based sibling of
      # the current-based collapse detector below.
      #
      # SUSTAINED is what separates this from the sag the latch exists to prevent re-detecting. A QC3
      # contract under ~2A load measured 6433-6712mV on a Mi A3 - above the threshold even at its
      # worst. Five consecutive passes is 45-70s at this loop cadence; no sag survives that.
      if [ -f $TMPDIR/.hvcontract ] && ! ${chDisabledByAcc:-false}          && ! _ge_pause_cap 2>/dev/null && present 2>/dev/null; then
        _lvb=
        { read -r _lvb < usb/voltage_now; } 2>/dev/null || :
        case "${_lvb:-x}" in ''|x|*[!0-9]*) _lvb=;; esac
        # VOLTAGE ALONE CANNOT TELL A SAG FROM A COLLAPSE, and the 6V line sits right on top of a
        # real operating point. Replaying a Mi A3's own records found it charging at 1.5A on a
        # USB_HVDCP_3 supply reading 5974048uV - twenty-six millivolts under the threshold, and
        # completely healthy. Releasing the latch there would re-detect a working contract, which is
        # the precise fault the latch exists to prevent.
        #
        # So require that nothing is actually flowing. That is what "lost" means, and it is the same
        # signal the collapse detector below already trusts -- so read it through the SAME function,
        # rather than through a second copy of the node list that only claimed to mirror it.
        #
        # The copy did not mirror it. _iin_ma converts through _se_input_ma and _se_icl_guard; this
        # loop took the first node that held digits, raw. On a Fairphone 5 that is usb/current_now
        # reading a mirrored 9375000 - 9.375 A into a phone whose own input_current_limit says
        # 5000000, and wireless/current_now carries the identical figure while wireless/online is 0.
        # The guard rejects it at 187% of the negotiated ceiling; this loop accepted it, cleared
        # .hvlost on every pass, and suppressed the one log line that would have named the collapse
        # on the single device where a collapse was actually happening.
        #
        # _iin_ma returns MILLIAMPS and already strips the sign, so the threshold below is 500, not
        # 500000. It answers rc=1 when nothing readable converts, which is the empty case handled
        # immediately after.
        _lin=$(_iin_ma) || _lin=
        # UNREADABLE INPUT IS NOT EVIDENCE OF A COLLAPSE. The comment said so and the code did the
        # opposite: an empty reading failed the first test and fell straight through to the release,
        # so a phone with no readable input node would drop the latch on voltage alone and re-detect
        # a working contract. Absence of a measurement has to fail toward leaving things alone.
        if [ -z "$_lin" ]; then
          rm -f $TMPDIR/.hvlost 2>/dev/null || :
        elif [ "$_lin" -ge 500 ] 2>/dev/null; then
          rm -f $TMPDIR/.hvlost 2>/dev/null || :
        elif [ -n "$_lvb" ] && [ "$(_mv "$_lvb")" -lt "${hvLostMv:-6000}" ] 2>/dev/null; then
          _lvc=$(cat $TMPDIR/.hvlost 2>/dev/null || echo 0)
          case "${_lvc:-x}" in ''|*[!0-9]*) _lvc=0;; esac
          _lvc=$(( _lvc + 1 ))
          echo $_lvc > $TMPDIR/.hvlost 2>/dev/null || :
          if [ "$_lvc" -ge ${hvLostPasses:-5} ] 2>/dev/null; then
            # rc24 CONTRACT POLICY: a sag is not a lost contract, and this clear was the loaded gun.
            # Sustained sub-6V while current still flows is what a QC3 supply looks like in a
            # low-voltage phase; clearing the latch here let the next rekick fire an apsd_rerun at a
            # live plug and renegotiate 9V down to 4.4V, which is the A3 outage. The latch now
            # clears on ONE event only: the cable physically coming out. Kept as a log line so the
            # condition is still visible in flight.log.
            rm -f $TMPDIR/.hvlost 2>/dev/null || :
            command -v _wlog >/dev/null 2>&1 && _wlog "supply low ($(_mv "$_lvb")mV for ${_lvc} passes while plugged) - contract latch HELD; only the input current limit may be lifted" || :
          fi
        else
          rm -f $TMPDIR/.hvlost 2>/dev/null || :
        fi
      else
        rm -f $TMPDIR/.hvlost 2>/dev/null || :
      fi


      # rc23f: A SECOND ENTRY, for the plug the daemon never saw arrive.
      #
      # The gate above needs freshPlug AND sawUnplug, and sawUnplug is set only in the `! present`
      # branch - the daemon has to have OBSERVED a clean unplug. When it did not, a phone that landed
      # on a bad contract stayed on it with no way back, because this is the only code that can ask
      # the charger to try again.
      #
      # Measured on a Pixel 9a (tegu, rc22), reported as "it said draining, flickered, and only
      # started charging after I unplugged and replugged a few times":
      #   15:35:07  plugged. vbus then oscillated 8850mV -> 25mV -> 0 -> 8650 -> 0 -> 5175 -> 0,
      #             ICL flipping 500mA/1.5A/3A. chDisabledByAcc was FALSE on every record, so ACC
      #             was not cutting anything - the supply itself kept collapsing.
      #   15:38:30  the user's own disconnect finally set sawUnplug.
      #   15:39:19  "plug: aimed for best contract, 0mV -> 8825mV" - and 35s later it was stable at
      #             8.1V/3A, charging at 4.4A.
      # The repair worked on the first attempt it was allowed to make. It was allowed to make it four
      # minutes late, and only because the user happened to replug. That is the defect: the user was
      # doing by hand what this block exists to do.
      #
      # WHY NOT REUSE THE COLLAPSE DETECTOR. That one requires input under 50mA for five consecutive
      # passes. Here real current flowed between the collapses, so it could never have fired.
      #
      # THE EXCLUSIONS ARE THE WHOLE SAFETY ARGUMENT, and they are the same three the collapse
      # detector uses, for the same reasons:
      #   ! .hvcontract     - we have NEVER held a high-voltage contract on this plug. A sag cannot
      #                       reach here, because winning one latches it and the latch is per-plug.
      #                       This is what keeps re-detection in the "free" half of the rule above.
      #   ! chDisabledByAcc - ACC's own capacity pause produces an identical low-voltage idle line.
      #   ! _ge_pause_cap   - a firmware-limit phone held at its limit does too, with the flag false.
      # Plus: sustained, never instantaneous. A negotiation in progress reads low for a few seconds,
      # and interrupting one is how a good contract gets thrown away.
      _aimStall=false

      # PRESENT, not online. Measured on a Mi A3 whose contract had collapsed: usb/present=1,
      # usb/online=0, USB_HVDCP_3 still negotiated, icl=0, vbus 5.9V - a supply that is attached and
      # delivering nothing, which is precisely the state this repair exists for. Requiring `online`
      # made the repair unreachable on the phones most likely to need it, because a collapse can take
      # the online flag down with it. The Pixel 9a report had online=1 throughout, so that case was
      # covered either way; this variant was not.
      #
      # This is a RELAXATION, so the window it opens is closed on the other side: the vbus test below
      # is now a BAND with a lower bound, so a cable with nothing behind it - the case `online` was
      # standing in for - still cannot reach the aim. Every other exclusion is unchanged.
      if [ ! -f $TMPDIR/.hvaim ] && [ ! -f $TMPDIR/.hvcontract ] && [ ! -f $dataDir/.rekick-off ] \
         && ! ${chDisabledByAcc:-false} && ! _ge_pause_cap 2>/dev/null && present 2>/dev/null; then
        _avb=
        { read -r _avb < usb/voltage_now; } 2>/dev/null || :
        case "${_avb:-x}" in ''|x|*[!0-9]*) _avb=;; esac
        # NO LOWER BOUND. I added one to replace the `online` check, reasoning that a line with
        # nothing behind it was not worth re-detecting. The 9a replay showed that is exactly wrong:
        # 14 of its records read vbus=0 with present=1, and vbus=0 while the cable is in IS the
        # collapsed state this repair exists for. The floor excluded its own target.
        # `present` and the sustain requirement are what keep this honest; re-detecting a genuinely
        # dead line is harmless and happens at most once per plug.
        if [ -n "$_avb" ] && [ "$(_mv "$_avb")" -lt "${hvLostMv:-6000}" ] 2>/dev/null; then
          _afc=$(cat $TMPDIR/.hvfloor 2>/dev/null || echo 0)
          case "${_afc:-x}" in ''|*[!0-9]*) _afc=0;; esac
          _afc=$(( _afc + 1 ))
          echo $_afc > $TMPDIR/.hvfloor 2>/dev/null || :
          [ "$_afc" -ge ${hvFloorPasses:-5} ] 2>/dev/null && _aimStall=true
        else
          # Off the floor: either a contract exists or one is being negotiated. Either way the count
          # restarts, so only a SUSTAINED floor can ever reach the aim.
          rm -f $TMPDIR/.hvfloor 2>/dev/null || :
        fi
      fi
      # The stall verdict above is a PRECONDITION of the aim, so it is computed before the aim's own
      # section begins. It also has to live outside it: t56 extracts that section as
      # `sed -n '/AIM FOR THE BEST CONTRACT/,/^      fi$/p'`, so a block placed inside it ends the
      # extraction at its own closing `fi` and every later assertion grades a fragment.

      # AIM FOR THE BEST CONTRACT THE CHARGER CAN GIVE, ONCE, AT PLUG TIME.
      #
      # Everything measured this session points at one rule: a charger re-detection is FREE before
      # a contract is established and DESTRUCTIVE afterwards. apsd_rerun re-runs the handshake -
      # at plug time that is exactly what negotiates 9V instead of 5V, and mid-session it is what
      # throws 9V away with no way back except a physical replug.
      #
      # rekick_usb already refuses to touch a live high-voltage contract. This is the other half:
      # when a plug lands on the 5V floor, give the charger one honest chance to do better rather
      # than accepting whatever the kernel happened to settle on. Some kernels negotiate lazily, or
      # settle low because a stale input limit was still capping the line when detection ran; both
      # are recoverable at this exact moment and at no other.
      #
      # Order matters. The input nodes are released HIGH first, because AICL measures what it is
      # allowed to draw: re-detecting while a 500mA limit is still in place teaches the charger that
      # 500mA is all this phone wants, and it settles there. Release, then detect, then leave it
      # alone forever.
      #
      # Bounded and quiet: only on the loop where a plug transition happened, only when the supply
      # is actually on the floor, never when the user has turned re-kick off, and never more than
      # once per plug. A phone that already negotiated well is untouched.
      # The freshPlug arm keeps BOTH of its original guards. _aimStall already proved them itself,
      # but restating them here means neither arm can ever reach the aim without them - an OR gate
      # that drops a guard on one side is how a re-detect gets fired at a live 9V contract.
      # rc24 (B2): never negotiate while ACC is holding the limit, and never at/above the pause.
      # This block ran at the TOP of the loop, before the pause at :1304/:1425, with no idea
      # whether a cut was in force - so a replug at 79% with the limit at 80% could undo a
      # current-cap pause and then spend up to 17s (sleep 2 + a 15s poll) with nothing enforced.
      if { { $freshPlug && ${sawUnplug:-false}; } || ${_aimStall:-false}; } \
         && ! $chDisabledByAcc && _lt_pause_cap \
         && [ "${_iclHeld:-0}" != 1 ] \
         && [ ! -f $TMPDIR/.hvcontract ] && [ ! -f $dataDir/.rekick-off ] && ! _wl_only; then
        sawUnplug=false
        # Once per plug, whichever entry got here. Cleared beside .hvcontract on unplug.
        true > $TMPDIR/.hvaim 2>/dev/null || :
        rm -f $TMPDIR/.hvfloor 2>/dev/null || :
        _mcv=
        { read -r _mcv < usb/voltage_now; } 2>/dev/null || :
        case "${_mcv:-x}" in
          ''|x|*[!0-9]*) : ;;
          *)
            # A high pre-read means a contract already exists: latch it and do nothing else.
            # Previously this branch simply fell through, leaving the contract unlatched until the
            # periodic check happened to catch it between load sags.
            if [ "$(_mv "$_mcv")" -ge "${hvLatchMv:-6500}" ] 2>/dev/null; then
              true > $TMPDIR/.hvcontract 2>/dev/null || :
            fi
            if [ "$(_mv "$_mcv")" -lt "${hvLatchMv:-6500}" ] 2>/dev/null; then
              # Release the input ceiling so detection is not measuring our own cap. High, and let
              # the driver clamp - the same rule the restore path uses.
              # Match on the SUPPLY NAME, not the whole path. The daemon is cd'd into
              # /sys/class/power_supply, so this glob yields one-slash paths (battery/current_max).
              # rc24 (B2): ALLOW-list, not deny-list, and through write(). The deny-list named
              # battery/bms/gauge only, so usb/, dc/ and tcpm-* were written - and :2815-2818
              # already measured one write to usb/current_max dropping a Pixel port to 100mA.
              # These are the same nodes _iclNodes selects at :2821; one rule, one place.
              for _mcf in */current_max */input_current_limit */input_current_settled; do
                [ -w "$_mcf" ] || continue
                case "${_mcf%/*}" in main|main-charger|mainchg|charger|gccd|bbc) :;; *) continue;; esac
                _cap_node "$_mcf" && continue
                write 5000000 "$_mcf" 0 || :
              done
              # rc24 CONTRACT POLICY: aim-high goes through the same gate as every other caller.
              # The lift above is always safe - it only raises a current limit. The APSD below is
              # re-detection, and on a plug that has already negotiated it is the write that turns
              # 9V into 4.4V. _hv_may_kick answers with the whole rule (no latch, no HV type, peak
              # under 5.5V this plug, input current at zero, not already kicked, `acc -sk off`
              # honoured), so a dead 5V SDP is still repaired and nothing else is touched.
              if _hv_may_kick; then
                true > $TMPDIR/.hvkicked 2>/dev/null || :
                for _mcf in */apsd_rerun; do
                  [ -w "$_mcf" ] && echo 1 > "$_mcf" 2>/dev/null || :
                done
                sleep 2
                for _mcf in */rerun_aicl; do
                  [ -w "$_mcf" ] && echo 1 > "$_mcf" 2>/dev/null || :
                done
              else
                command -v _wlog >/dev/null 2>&1 && _wlog "aim: lifted the input limit, withheld re-detection (this plug has a contract or is not dead)" || :
              fi
              # WATCH LONG ENOUGH TO SEE THE ANSWER. A QC/PD handshake is not finished when the
              # AICL write returns: it steps the voltage up over several seconds. Sampling once
              # after 3s caught the supply mid-transition and logged "4542mV -> 4340mV", a DROP,
              # on a run whose real outcome was a 7.3V QC3 contract at 2A a few seconds later.
              # A log that reports the opposite of what happened is worse than no log - it would
              # have sent the next person debugging this in exactly the wrong direction.
              #
              # Poll instead, and keep the BEST value seen: negotiation is monotonic upward here,
              # and the peak is the contract that was actually won. Bounded at ~15s, and it breaks
              # out as soon as a high-voltage step lands, so a phone that negotiates fast is not
              # made to wait.
              _mcv2=${_mcv:-0}; _mcw=0
              while [ $_mcw -lt 15 ]; do
                sleep 3
                _mcw=$(( _mcw + 3 ))
                _mcvn=
                { read -r _mcvn < usb/voltage_now; } 2>/dev/null || :
                case "${_mcvn:-x}" in
                  ''|x|*[!0-9]*) : ;;
                  *) [ "$_mcvn" -gt "${_mcv2:-0}" ] 2>/dev/null && _mcv2=$_mcvn
                     if [ "$(_mv "$_mcvn")" -ge "${hvLatchMv:-6500}" ] 2>/dev/null; then _mcw=15; fi ;;
                esac
              done
              # Won a contract? Latch it immediately, so the very next loop cannot re-kick it away
              # during a load sag before the periodic check above has run.
              [ "$(_mv "${_mcv2:-0}")" -ge "${hvLatchMv:-6500}" ] 2>/dev/null && { true > $TMPDIR/.hvcontract 2>/dev/null || :; }
              command -v _wlog >/dev/null 2>&1 && _wlog "plug: aimed for best contract, $(_mv "${_mcv:-0}")mV -> $(_mv "${_mcv2:-0}")mV" || :
            fi ;;
        esac
      fi

      # rc20: native firmware limit -- just keep the levels synced and let the firmware
      # hold/resume. Re-source $config so AccA limit changes apply live. No switch toggle,
      # no current-cut, no overshoot/drain. (Low-battery shutdown + thermal are handled by
      # the firmware/OS in this mode; opt out with $dataDir/.no-native-limit for the
      # generic switch logic below.)
      _srccfg
      if [ -n "${gcsl:-}" ] && [ "${chargingSwitch[*]-}" != "${_initSwitchConfig:-}" ]; then
        _reexec "$config" --init
      fi
      if $nativeLimit; then
        # rc21: the native (Tensor charge_stop_level) path continues before
        # is_charging() is ever reached, so it never ran the defensive _srccfg the
        # switch path uses. A terminal/third-party non-atomic write that left the
        # config truncated then killed the daemon HERE on a Pixel 9a (the Mi A3,
        # switch path, survived via _srccfg). Load defensively here too, and guard
        # sync_native_limit / mask_capacity so a broken read can never abort the
        # loop. The firmware limit keeps holding regardless, but the daemon must
        # not fall over.
        _srccfg
        # rc24: the thermal cutoff, which this branch has never reached (see _temp_shutdown_check).
        # Placed straight after _srccfg so it runs on a config we have just re-read, and before any
        # of the firmware-limit work below -- a pack over shutdown_temp must not wait on it.
        _temp_shutdown_check
        # rc21: say so when the switch shown in settings is NOT what holds the limit. This branch
        # `continue`s before the generic switch logic, so on a phone with a firmware limit the
        # configured chargingSwitch is never written -- yet AccA still displays it. A Pixel 4a 5G
        # owner chasing an occasional charger blip spent the report hunting a switch that had
        # never been in use, because nothing anywhere said which mechanism was actually holding.
        # Warning only: the firmware limit is the right thing to be using, so behaviour is
        # unchanged and a user's chosen switch is still never silently overwritten.
        if [ -n "${chargingSwitch[0]-}" ] && [ "${chargingSwitch[0]}" != "$gcsl" ]; then
          warn_once_per nativeshadow 86400 "ACC: this phone has a firmware charge limit and that is what holds your limit. The charging switch listed in settings (${chargingSwitch[0]##*/}) is not being used, so changing it will not change anything." || :
        fi
        # rc22c: run the app-idle probe on the FIRMWARE-LIMIT path too.
        #
        # This branch continues before is_charging(), where the probe used to live, so idleApps did
        # nothing whatsoever on a phone with a native limit - accepted, stored, echoed back, and
        # ignored. Same branch and same failure as the allowIdleAbovePcap bug rc21 fixed.
        #
        # It must sit ABOVE sync_native_limit: pause_now lowers capacity[3], and sync_native_limit
        # is what writes that level into the firmware. Below it, the pause would not reach the
        # hardware until the next pass.
        #
        # Gated on present() so an unplugged phone never pays for the dumpsys, matching the
        # $isCharging gate on the switch path. Empty idleApps returns before the fork either way.
        present 2>/dev/null && idle_apps_check || :
        sync_native_limit || :
        native_unlatch || :
        native_icl_restore || :
        native_verify_backstop || :
        # rc24: the charging-current and charging-voltage limits, which this branch has never
        # reached. They live inside is_charging(), and this branch `continue`s before is_charging()
        # is ever called -- the same hole that already swallowed allowIdleAbovePcap (rc21),
        # idleApps (rc22c), mask_capacity and auto_shutdown (rc23c). Nobody had checked these two.
        #
        # Measured on two Pixels with a firmware limit: maxChargingCurrent was accepted, stored,
        # displayed by acc -i and AccA, and enforced by nothing. A reporter's Pixel 4a 5G (SM7250)
        # carried maxChargingCurrent=(925) that never expanded to node entries, its write-ledger
        # holding 22 voltage writes and ZERO current writes; a Pixel 6a (Tensor) here left the pack
        # at 1.9A against a 500mA cap and wrote no node. A Mi A3, whose switch is not native,
        # applies the same cap correctly -- so this is the branch, not the hardware.
        #
        # native_icl_restore owns the resume verdict; Tensor status can remain Not charging briefly.
        if present 2>/dev/null && [ "${_iclHeld:-0}" != 1 ]; then
          if [ -f $TMPDIR/.mcc-read ]; then
            if [ -n "${maxChargingCurrent[0]-}" ]               && { [ -z "${maxChargingCurrent[1]-}" ] || [[ "${maxChargingCurrent[1]-}" = -* ]]; }               && grep -q / $TMPDIR/ch-curr-ctrl-files 2>/dev/null
            then
              set_ch_curr ${maxChargingCurrent[0]} || :
              . $execDir/write-config.sh own:mcc || :
            fi
          else
            . $execDir/read-ch-curr-ctrl-files-p2.sh
          fi
          # ...and then WRITE the expanded entries, which is a separate job from set_ch_curr.
          #
          # set_ch_curr above only fires while the config still holds a BARE value -- its guard is
          # `[ -z "${maxChargingCurrent[1]-}" ]`, meaning "not yet expanded to node entries". Once
          # expanded, re-applying is apply_on_plug's job, and apply_on_plug lives inside
          # is_charging(), which this branch never reaches. So a cap set before a daemon restart was
          # applied once and then silently dropped: measured on a Pixel 6a, one node held 1260000
          # before an `acc -D restart` and none held it for the next three minutes after.
          #
          # is_charging() pairs set_ch_curr with apply_on_plug for exactly this reason; the native
          # path needs the same pair.
          apply_on_plug || :
        fi
        # SAME GATE AS THE CURRENT PATH ABOVE, for the same measured reason.
        #
        # This branch read battery/status directly while the current branch beside it had already
        # moved to _iclHeld. That split is not defensible on the hardware this file documents at
        # 2626-2635: bluejay reads "Not charging" for a sample at a time while charging perfectly
        # normally, and a firmware hold can keep it there for a full 96s window. A bare
        # maxChargingVoltage set during either stretch never expanded to node entries, so the cap
        # was displayed by acc -i and AccA and enforced by nothing - the exact defect that was
        # fixed for mcc and left standing for mcv.
        #
        # native_icl_restore owns the resume verdict; _iclHeld is the firmware's own pause
        # signature read off the vote, and it does not flap the way status does.
        if present 2>/dev/null && [ "${_iclHeld:-0}" != 1 ]; then
          if [ -n "${maxChargingVoltage[0]-}" ]             && { [ -z "${maxChargingVoltage[1]-}" ] || [[ "${maxChargingVoltage[1]-}" = -* ]]; }             && [ -f $TMPDIR/.mcv-read ]
          then
            set_ch_volt ${maxChargingVoltage[0]} || :
            . $execDir/write-config.sh own:mcv || :
          fi
        fi
        # ...and the RELEASE, which the apply above is useless without. is_charging() carries both
        # (an apply, and a `set_ch_curr -` when the config no longer holds a cap); adding only the
        # apply meant a native-limit phone could take a cap and never give it back. Measured on a
        # Pixel 6a: `acc -s maxChargingCurrent=` left usb/current_max and main-charger/current_max
        # pinned at 500000 while the config and the UI both reported no limit.
        #
        # Deliberately OUTSIDE the charging gate above: releasing a node needs no live reading, and
        # the daemon spends most of its life here not charging. Same reasoning the voltage release
        # carries in is_charging().
        [ -n "${maxChargingCurrent[0]-}" ] || [ -f $TMPDIR/.mcc-settling ] || (_accdRelease=true; set_ch_curr - || :)
        [ -n "${maxChargingVoltage[0]-}" ] || (_accdRelease=true; set_ch_volt - || :)
        # Cool-down cycling is the one feature lost to this branch that is NOT being restored here.
        # It works by repeatedly pausing and resuming charging to shed heat, and on a phone whose
        # limit is held by firmware that means fighting the firmware every cycle -- the daemon
        # lowering a level the charger is simultaneously enforcing. Implementing it blind would risk
        # the thing this branch exists to protect. max_temp still pauses correctly here, through
        # sync_native_limit's own hysteresis, so the pack is not left unprotected; only the
        # ratio-based cycling is unavailable. Say so once instead of pretending.
        if [ -n "${cooldownCurrent-}" ] || [ -n "${cooldownRatio[0]-}" ]; then
          warn_once_per nativecooldown 86400 "ACC: cool-down cycling is not applied on this phone. Its charge limit is held by the firmware, and cycling against it is not safe. Your temperature limit is still enforced -- charging still pauses at max_temp and resumes at resume_temp." || :
        fi
        # Same category, same honesty: force_off drives flip_sw, and this branch deliberately refuses
        # to hand a firmware-limit phone to the generic switch logic because none of those candidates
        # hold here. The setting cannot work on this hardware, so say so rather than accept it.
        if ${forceOff:-false}; then
          warn_once_per nativeforceoff 86400 "ACC: 'force off' cannot be applied on this phone. It works by driving a charging switch, and this phone's limit is held by the firmware instead. Your charge limit is still being enforced." || :
        fi
        # The Capacity Mask has to run here too. It is a DISPLAY feature and has
        # nothing to do with how charging is held, but it lives inside
        # is_charging(), and this branch continues before is_charging() is ever
        # called - so on every native-firmware-limit phone (Pixel / Tensor, via
        # google,charger/charge_stop_level) enabling the mask did nothing at all,
        # silently. Confirmed on a Pixel 9a: config read back as
        # capacity_mask=true, acc -sp agreed, and the daemon never created
        # .mask-n or .mask-on and never froze Android's level, while the same
        # build masked correctly on a Mi A3 whose switch is not native.
        mask_capacity || :
        # rc23c: the low-battery shutdown check, which lives at the bottom of the loop and which
        # this branch has never reached. Placed here so it runs before every one of this branch's
        # three exits, and above the nap so a phone at its shutdown level is never left napping
        # through it. Same function the switch path calls; the logic is shared, not duplicated.
        auto_shutdown || :
        # rc21: honour allow_idle_above_pcap on firmware-limit phones.
        #
        # This branch `continue`s before is_charging(), and the ONLY place that reads
        # allowIdleAbovePcap is inside it -- so on every phone with a native limit (any Pixel
        # with google,charger) "never sit above the limit, cycle down to resume" was accepted,
        # written to config, echoed back by acc -sp, and then silently ignored. A Pixel 3a owner
        # reported it as the battery indicator being stuck above the pause limit "after being in
        # bypass mode", which is precisely the state the setting exists to prevent.
        #
        # Fall through to the generic idle-avoidance instead of duplicating it here: that code is
        # field-hardened (xIdleCount budget, the sweet/M2101K6G churn fix) and was measured doing
        # the right thing on a Mi A3 -- input cut, battery discharging toward resume. The firmware
        # limit has already been synced above, so it keeps holding either way.
        #
        # Narrow on purpose: only when the user explicitly set the non-default false AND the
        # battery is at or above the pause level. Phones leaving it TRUE keep the pure native path
        # exactly as before, so the common case is untouched.
        # Cleared on EVERY pass before it can be set, so it can never leak into a later loop
        # where the user has raised the limit, turned the setting back on, or dropped below it.
        _nativeIdleAvoid=false
        if $allowIdleAbovePcap || ! _ge_pause_cap 2>/dev/null; then
          # rc23b: this is the exit a default firmware-limit phone takes on EVERY pass
          # (allowIdleAbovePcap set true; the SHIPPED default is false), measured 8 of 8 naps on
          # a Pixel 6a. See _nap_native.
          _nap_native
          continue
        fi
        # rc22: DO NOT hand a firmware-limit phone to the generic switch logic. Falling through
        # sends it into cycle_switches, and every candidate that does not hold costs a full
        # not_charging verification -- 35 one-second iterations each. The main loop is stopped for
        # the whole sweep: no flight.log, no sync_native_limit, and the firmware levels frozen at
        # whatever they held when it started.
        #
        # Device-proven on a Pixel 6a. Config said pause at 74% and the level was 42%, yet
        # charge_stop_level sat at 41 and the phone would not charge. acc.lock pointed at a live
        # pid in state S, so every health check said "daemon alive" while flight.log had not moved
        # in 30s; the child subshell's log grew 644 -> 5440 lines over 90s working through the
        # candidate list. `acc -D restart` recovered it instantly.
        #
        # And the sweep cannot succeed anyway: the generic toggle does not gate Tensor's charge
        # path at all, which is the entire reason the native path exists. So this was an unbounded
        # freeze in exchange for nothing. A frozen daemon enforces no limit, which is a worse
        # outcome than one setting going unhonoured -- say so plainly and keep the firmware limit,
        # which is still holding correctly throughout.
        if ! ${_niaWarned:-false}; then
          _niaWarned=true
          warn_once_per nativenoidle 86400 "ACC: 'never sit above the limit' cannot be applied on this phone. Its charge limit is held by the firmware, and the only way to drain down to the resume level would be a charging switch this hardware does not honour. Your limit is still being held; the battery will rest at it instead of cycling down." || :
        fi
        # rc23b: third exit out of the firmware-limit branch, same nap as the other two.
        _nap_native
        continue
      fi

      # The `continue` is deliberate -- the caller must not run the resume logic that would fight
      # this cut -- but it also skips is_charging(), and is_charging() is where _srccfg re-reads
      # the config. So while the backstop held, ACC stopped looking at config.txt entirely: a user
      # raising their pause level in AccA, or clearing the limit outright, changed nothing until
      # the cell had drained all the way to the OLD pause. Re-read here, so the next pass
      # evaluates the hysteresis against what the user now actually wants.
      if leak_backstop; then
        _srccfg
        # The thermal cutoff also lives inside is_charging(), so it was skipped for as long as the
        # hold lasted -- and a hold can last hours while the cell drains to the limit. Not charging
        # usually means cooling, but CPU load does not care that the input is cut, so the one check
        # that must never be missed is added here directly. Deliberately NOT a call to
        # is_charging(): that would run the resume logic this `continue` exists to keep away from
        # the leak cut. Additive and fail-safe, exactly like the copy above -- coerce a garbage
        # threshold, band-check it, demand a real reading, and do nothing without one.
        _lst=${temperature[3]}; case "$_lst" in ''|*[!0-9]*) _lst=55;; esac
        { [ "$_lst" -ge 40 ] && [ "$_lst" -le 70 ]; } 2>/dev/null || _lst=55
        _ltn=$(temp_now 2>/dev/null) || _ltn=
        case "${_ltn:-x}" in ''|*[!0-9-]*) _ltn=;; esac
        [ -z "$_ltn" ] || [ "$_ltn" -lt $(( _lst * 10 )) ] || shutdown
        _nap ${loopDelay[1]:-9}
        continue
      fi

      # A wrong current polarity can report Charging while our switch still holds the input off.
      # At/below resume, route our hold through the temperature-checked release below.
      if is_charging && { ! $chDisabledByAcc || ! _le_resume_cap || _thermal_hold_active; }; then

        xIdle=false
        # A failed cut confirmation leaves ownership false; it does not cancel
        # the temperature policy. Keep its latch until the pack actually cools.
        $chDisabledByAcc || _thermal_hold_active || mtReached=false

        # disable charging after a reboot, if min < capacity < max
        if _band_hold; then
          if ! ${chDisabledByAcc:-false} || ${freshPlug:-false}; then
            if disable_charging && ${chDisabledByAcc:-false}; then
              _bhFail=0; _cap_mark
            else
              _bhFail=$(( ${_bhFail:-0} + 1 ))
              [ $_bhFail -lt 3 ] || { _bhFail=0; rm -f $TMPDIR/.capHold 2>/dev/null || :; }
            fi
            force_off
            sleep ${loopDelay[1]}
            rm $TMPDIR/.minCapMax 2>/dev/null || :
            continue
          fi
        elif [ -f $TMPDIR/.capHold ]; then
          rm -f $TMPDIR/.capHold 2>/dev/null || :
        fi

        # disable charging under <conditions>
        if _thermal_hold_active || _ge_pause_cap; then
          _gp=false; [ -n "${pause_capacity+x}" ] || ! _ge_pause_cap 2>/dev/null || _gp=true
          if ! $allowIdleAbovePcap && [ $xIdleCount -lt 2 ] && [ ! -f $dataDir/.user-locked ] \
            && { cap_idle_threshold || ${_nativeIdleAvoid:-false}; }; then
            # if possible, avoid idle mode when capacity > pause_capacity
            (cat $config > $TMPDIR/.cfg
            config=$TMPDIR/.cfg
            prioritizeBattIdleMode=no
            cycle_switches_off
            # Shared name with acc.sh's test_charging_switch_, and safe for the
            # same reason as .config above: every CLI arm that writes .sw (-t,
            # -e, -d) stops this daemon and takes the lock before it does, so a
            # writer here and a writer there cannot exist at the same moment.
            # enable_charging consumes and deletes it, which is the handoff.
            echo "chargingSwitch=(${chargingSwitch[@]-})" > $TMPDIR/.sw
            force_off)
            chDisabledByAcc=true
            # rc21: spend the budget HERE, where the attempt is made. The only other
            # increment is gated on _le_pause_cap (cap <= pause), but this branch only runs
            # when cap_idle_threshold is true (cap >= pause+2), and both sit in the same
            # is_charging iteration -- so that increment is unreachable from here and
            # xIdleCount never left 0. The "-lt 2" bound above therefore never expired and
            # cycle_switches_off re-ran every loop for as long as the level stayed above the
            # limit: endless charging-switch churn, and enough momentary on-states to trip
            # the lockhold warning about a switch that was in fact holding (field report,
            # sweet/M2101K6G: ~40 toggles in 21 min while pinned at 91%).
            xIdleCount=$((xIdleCount + 1))
            [ $_status != Discharging ] || xIdle=true
          else
            # rc(6.4-rc2): "|| :" -- disable_charging returns 7 on TOTAL switch failure
            # (no node could stop charging). The daemon runs under "set -eu", so an
            # unguarded plain call here EXITS the daemon (verified on mksh), which fires
            # exxit -> re-enables charging -> the limit is gone AND the rc19 give-up
            # monitor below never runs. Swallow the failure so the loop continues to that
            # monitor and keeps retrying. (Calls inside is_charging are if-suppressed and
            # safe; only these then-body call sites needed guarding.)
            disable_charging || :
            force_off
          fi
          ! $_gp || _cap_mark
          ! ${resetBattStats[0]:-false} || {
            # reset battery stats on pause
            resetbs
          }
          # ── rc19: runtime contract monitor + breach notify (NO external scan) ──
          # disable_charging above ALREADY ran the daemon's own in-process,
          # current-verified switch locker (cycle_switches_off), which auto-selects and
          # LOCKS a working switch. We must NOT spawn the external acc-switch-scan.sh
          # here (rc16 did): it `acca -D stop`s the daemon and toggles switches in a
          # detached process Android can kill -- a kill leaves a current node at 0 (NO
          # CHARGE until reboot) and holds a scan lock that blocks the user's manual
          # scan ("another scan already running"). Two auto-lockers also raced. Now the
          # in-process locker is the ONLY auto path; below we just monitor + surface it.
          # Debounced so a transient plug/unplug blip is never mistaken for charging.
          # rc(6.4): gate on present (cable attached), NOT online. An input-cut switch
          # (input_suspend, current_max 0) drives */online to 0 while still plugged, so the
          # old online gate made this monitor BLIND on exactly the cut-switch devices that
          # most need it (Xiaomi/HyperOS): a non-holding cut would read online=0 -> treated
          # as "unplugged" -> breach cleared -> overcharge undetected. present stays 1.
          if present && { _thermal_hold_active || _ge_pause_cap; } && ! not_charging && [ "${_status-}" != Unknown ] \
             && sleep 2 && present && { _thermal_hold_active || _ge_pause_cap; } && ! not_charging && [ "${_status-}" != Unknown ]
          then
            # A switch is SELECTED (automatic or user-locked). Both must be monitored: without the
            # " --" marker an automatic pick used to fall into the else arm, which only notifies and
            # never blacklists, so a non-holding automatic switch was never replaced. .user-locked --
            # touched only by a non-daemon write -- is what separates the two below.
            if [ -n "${chargingSwitch[0]-}" ]; then
              # CONTRACT MONITOR: a LOCKED switch is not holding the limit. After a few confirmed
              # loops: if the USER locked it (.user-locked), WARN them (rc8) -- NEVER auto-replace a
              # manual lock; otherwise (an AUTO-locked switch) unlock + blacklist it so the in-process
              # locker picks a different one next loop (cycle_switches honors $TMPDIR/.sw-blacklist).
              lf=$(cat $TMPDIR/.lockfail-count 2>/dev/null || echo 0); lf=$((lf + 1))
              echo $lf > $TMPDIR/.lockfail-count
              if [ $lf -ge 3 ]; then
                if [ -f $dataDir/.user-locked ]; then
                  warn_once_per lockhold 21600 "⚠️ ACC: your locked charging switch isn't holding the charging limit. Pick another in AccA - ACC will not change a locked switch for you."
                else
                  _swText="${chargingSwitch[*]}"
                  echo "${_swText% --}" >> $TMPDIR/.sw-blacklist
                  notif "⚠️ ACC: the auto-selected charging switch stopped holding the charging limit - selecting another."
                  # notif alone is a popup: it leaves nothing behind for the diagnostic bundle, and
                  # this is one of the three places a switch can silently disappear.
                  command -v warn_once_per >/dev/null 2>&1 && warn_once_per swclear-lockfail 3600                     "ACC dropped the charging switch '${_swText% --}': it stopped holding the charging limit for 3 confirmed loops. Blacklisted for this boot; another will be selected."
                  $TMPDIR/acca $config --set charging_switch= 2>/dev/null || :
                  chargingSwitch=()
                  rm $TMPDIR/.lockfail-count 2>/dev/null || :
                fi
              fi
            else
              # Nothing locked yet and the in-process locker has not stopped charge this
              # loop; it retries automatically next loop. Just surface it, bounded, then
              # give up loudly -- never silently uncapped, never spawn an external scan.
              ac=$(cat $TMPDIR/.autolock-count 2>/dev/null || echo 0); ac=$((ac + 1))
              echo $ac > $TMPDIR/.autolock-count
              if [ $ac -le 6 ]; then
                [ -f $TMPDIR/.breach ] || { notif "🔍 ACC: selecting a charging switch that holds the charging limit…"; touch $TMPDIR/.breach; }
              elif [ ! -f $TMPDIR/.autolock-gaveup ] \
                && { _thermal_hold_active || [ "${capacity[3]:-100}" -gt 100 ] || [ "$(batt_cap)" -ge $(( ${capacity[3]:-100} + 2 )) ] 2>/dev/null; }; then
                touch $TMPDIR/.autolock-gaveup
                warn_once_per nostop 21600 "⚠️ ACC: charging continued during a thermal or capacity hold. In AccA, open the config editor and tap 'Find my charging switch'. This device may need a switch ACC does not have yet."
              fi
            fi
          else
            # not breaching (stopped at the limit, below it, or UNPLUGGED): clear the
            # per-loop markers. The full campaign reset happens in is_charging when
            # charging genuinely stops.
            rm $TMPDIR/.breach $TMPDIR/.lockfail-count 2>/dev/null || :
          fi 2>/dev/null || :
          # rc23b: the idle-avoidance exit. Same nap as the exit above -- see _nap_native.
          _nap_native
          rm $TMPDIR/.minCapMax 2>/dev/null || :
          continue
        fi

        # cooldown cycle

        _cdReload=false
        _cdChargeUntil=
        while [ -n "${cooldownRatio[0]-}" ]; do
          [ -n "${cooldownRatio[1]-}" ] || break

          _cd_check || break
          if _cd_due; then
            cooldown=true
          else
            break
          fi

          # rc20-alpha: cooldown toggles the charging switch (or pokes current caps), and that
          # tears down a live VOOC/SuperDart/HyperCharge session -- the firmware then falls back
          # to 500mA USB until a physical replug, so ONE cooldown cycle ruins the whole charge
          # (Realme GT Neo 2 field report: full 4400mA below the cooldown level, 500-600mA stuck
          # above it, normal with ACC off -- AccA's cooldown picker defaults to 60%, his exact
          # boundary). Skip the cycle while a session is live and say so once a day. Safety is
          # untouched: max_temp pause and shutdown_temp still fire; only the comfort throttle is
          # skipped. Testers: touch $TMPDIR/.fcguard-off restores the old behavior live.
          # ON by default: this is a confirmed fix, not a policy. The cooldown cycle toggles the
          # charging switch, and a VOOC/SuperDart/HyperCharge handshake does not survive a toggle -
          # the charger drops to 500 mA USB until the cable is physically pulled. So on those
          # phones the cycle does not throttle a fast charge, it destroys it for the rest of the
          # session. Confirmed on a Realme GT Neo 2: full speed below the cooldown level, 500 mA
          # stuck above it, normal with ACC off.
          # Reachable only when ALL of: the phone exposes a live-session node (see _fcNodes), the
          # user enabled cooldown, and a session is actually live. On every other phone this line
          # is dead code. Temperature safety is untouched - max_temp still pauses and shutdown_temp
          # still fires; only the comfort throttle is skipped, and the user is told once a day.
          # $TMPDIR/.fcguard-off disables it live, no reflash; $dataDir/.fcguard-off keeps it off across
          # reboots for a user who prefers the cooldown cycle over a fast charge (hot-climate RMX3370).
          if $cooldown && _cdthr_cycle; then continue; fi
          ${_cdReload:-false} && break

          # Vendor hysteresis must not start a switch/current cycle below its own trigger.
          _cd_due trigger || break
          if $cooldown && fast_session; then
            warn_once_per fcguard 86400 "ACC: skipped the cooldown cycle while fast charge is active - toggling would drop it to slow USB until you replug. (To cool down anyway and accept slow charging: acc --fcguard off)"
            cooldown=false
            break
          fi

          _lt_pause_cap && [ $(temp_now) -lt $(( ${temperature[1]} * 10 )) ] && is_charging || break

          # Vendor recovery can interrupt the charge half, but cannot spend its remaining time.
          if [ -n "${_cdChargeUntil:-}" ]; then
            _cdRemain=${cooldownRatio[0]}
            if _cd_clock; then _cdRemain=$(( _cdChargeUntil - _cdNow )); fi
            [ "$_cdRemain" -le "${cooldownRatio[0]}" ] || _cdRemain=${cooldownRatio[0]}
            if [ "$_cdRemain" -gt 0 ]; then
              _cd_wait "$_cdRemain" || break
              ${_cdHandoff:-false} || _cdChargeUntil=
              continue
            fi
            _cdChargeUntil=
          fi

          # Every wait in the cycle watches the plug. The loop gate above runs once per cycle, and a
          # cycle is cooldown_charge + cooldown_pause (60s on the RMX3370 report), so an unplug in
          # the middle kept Android frozen at "AC powered, charging" for up to a whole cycle. present
          # is builtin reads of the kernel nodes, never Android's (frozen) view.
          #
          # During the hold the switch is off, and present falls back to online and then to the
          # status - both of which can read "unplugged" on a phone whose switch cuts the input. So
          # the hold trusts only real present nodes and otherwise waits it out as before.
          _cd_held() { [ -n "${_presentF:-}" ] || return 0; present; }
          _cdGone=false

          if [ -z "${cooldownCurrent-}" ]; then
            # Freeze Android's plug state ONLY on a switch that makes the charger vanish.
            #
            # The freeze exists so the notification does not flash "unplugged" on every hold. A
            # switch like oplus mmi_charging_enable never drops the charger - the kernel keeps
            # online=1 and Android already shows the true "plugged, not charging" - so freezing
            # there only lies: the RMX3370 status bar showed the charging icon during the hold
            # and the other icon during the charge, and ColorOS mixes its own battery service in,
            # so rewriting the status could not fix it. Measured once per switch: the first hold
            # runs unfrozen and reads the kernel online nodes; a switch that dropped them gets the
            # freeze from then on (one flash, once), everything else is never touched.
            if [ -z "${_cdFreeze-}" ] || [ "${_cdFreezeSw-}" != "${chargingSwitch[*]-}" ]; then
              _cdFreeze=unknown; _cdFreezeSw="${chargingSwitch[*]-}"
            fi
            if [ "$_cdFreeze" = true ]; then
              dsys_batt set ac 1
              dsys_batt set status 4 >/dev/null 2>&1 || :
            fi
            # The hold is timed from the cut, not from after it: disable_charging confirms the cut
            # with its own sleeps, and waiting the full cooldown_pause on top made a 15s hold 16-19s
            # on the RMX3370 (write ledger). Only the remainder is waited here.
            _cdT0=$(date +%s 2>/dev/null) || _cdT0=
            disable_charging || :
            if [ "$_cdFreeze" = unknown ]; then
              sleep 2
              if online; then _cdFreeze=false
              else
                _cdFreeze=true
                dsys_batt set ac 1
                dsys_batt set status 4 >/dev/null 2>&1 || :
              fi
            fi
            # One flight line per half. The loop never recorded, so a cooldown session showed up as
            # "no flight record while plugged" (RMX3370: 14 min, read as a hung daemon) and left no
            # data for the one period a cooldown report is about. Tagged so the halves are readable.
            flight_rec cd-hold || :
            _cdHold=${cooldownRatio[1]:-${loopDelay[0]}}
            case "$_cdHold:$_cdT0" in
              *[!0-9:]*|:*|*:) ;;
              *) _cdHold=$(( _cdHold - ( $(date +%s 2>/dev/null || echo $_cdT0) - _cdT0 ) ))
                 [ $_cdHold -ge 0 ] || _cdHold=0;;
            esac
            _cd_wait $_cdHold _cd_held || { _cd_held && break; _cdGone=true; }
            # rc22: re-check the temperature across the sleep. The loop's own gate above tested it
            # BEFORE the off-phase, and this re-enable is on the other side of a wait that can run
            # for a whole cooldownRatio. A pack that crossed max_temp during it would be handed
            # charging back for another full cycle before the gate catches up. Cooling with the
            # switch off makes that unlikely but not impossible under load, and it is the same
            # shape as the three re-enable paths that DID let charging resume over the limit.
            _cd_check || break
            _temp_hold || enable_charging
            if $_cdGone; then break; fi
            [ "$_cdFreeze" != true ] || dsys_batt set status 2 >/dev/null 2>&1 || :
            flight_rec cd-charge || :
            # The `set ac 1` above is cosmetic (it stops the notification flickering while the
            # switch is toggled) but it also stops Android's battery updates, and a long
            # cooldown on a hot phone never leaves this loop -- so before rc20 the level stayed
            # frozen for the whole cooling period: the reading users saw stuck, and "charging"
            # still shown after unplugging.
            #
            # rc20 fixed that by RESETTING the override here, every cycle. That worked, but it
            # meant one freeze and one un-freeze per cycle: BatteryService flipped in and out of
            # override mode continuously. Measured on a Mi A3 at cooldownRatio 5/5: 19 override
            # transitions in 120s.
            #
            # The freeze does two jobs at once -- hold the plug state (wanted, so the notification
            # does not flicker while the switch toggles) and, as a side effect, hold the level
            # (not wanted). Dropping the override to let the level move is what caused the churn,
            # and there is no way to both release it every cycle AND avoid the transition. So keep
            # the override and refresh what it DISPLAYS instead. batt_cap is honest here: under
            # .dsys-override it reads the kernel node directly (batt-interface.sh:364), so this
            # can never re-assert its own stale value in a loop, and the limit still reads the
            # kernel regardless of what the status bar shows -- a lingering override has no safety
            # impact, only a cosmetic one. The numeric guard matters because batt_cap coerces an
            # unreadable result to 100 as a fail-safe, and publishing 100 would be a lie.
            #
            # Refresh TWICE across the charge half -- once now, once at its midpoint -- so the
            # displayed level is never more than half a charge-half stale. The kernel read is a
            # builtin (no fork) under an override, so the extra call is nearly free.
            #
            # Only when the Capacity Mask is OFF: with the mask on, that override belongs to
            # mask_capacity (it is the whole feature), and touching it here would wipe the mask a
            # moment after it was applied -- device-caught: the mask never survived a loop.
            _cd_refresh() {
              ${capacity[4]:-false} && return 0
              [ "$_cdFreeze" = true ] || return 0
              _cdLvl=$(batt_cap)
              case ${_cdLvl:-x} in
                ''|*[!0-9]*) ;;
                *) dsys_batt set level $_cdLvl >/dev/null 2>&1 || :;;
              esac
              return 0
            }
            _cd_refresh
            _cdHalf=${cooldownRatio[0]:-${loopDelay[0]}}
            _cdChargeUntil=
            case $_cdHalf in
              ''|*[!0-9]*) ;;
              *) _cd_clock && _cdChargeUntil=$(( _cdNow + _cdHalf )) || :;;
            esac
            case $_cdHalf in
              ''|*[!0-9]*) sleep ${loopDelay[0]};;
              *) if [ $_cdHalf -ge 4 ]; then
                   _cd_wait $(( _cdHalf / 2 )) || break; _cd_refresh; _cd_wait $(( _cdHalf - _cdHalf / 2 )) || break
                 else
                   _cd_wait $_cdHalf || break
                 fi;;
            esac
          else
            (set_ch_curr ${cooldownCurrent:--} || :)
            _cd_wait ${cooldownRatio[1]:-${loopDelay[0]}} _cd_held || break
            if [[ .${cooldownCurrent-} = .*% ]]; then
              set_temp_level $tempLevel
            else
              [ -n "${maxChargingCurrent[0]-}" ] || set_ch_curr -
            fi || :
            _cdChargeUntil=
            _cd_clock && _cdChargeUntil=$(( _cdNow + ${cooldownRatio[0]:-${loopDelay[0]}} )) || :
            _cd_wait ${cooldownRatio[0]:-${loopDelay[0]}} || break
          fi
        done
        _cdthr_release

        # CRITICAL, and now the ONLY un-freeze: the cooldown cycle calls `dsys_batt set ac 1`
        # to keep Android showing "charging" while it toggles the switch, which stops Android's
        # battery updates. The cycle above no longer resets the override (it refreshes the
        # displayed level inside it instead), so this line alone is what hands Android's battery
        # state back when cooling ends. The loop-top cleanup cannot run while we are inside that
        # while-loop, so it has to happen here.
        #
        # Do not remove or make conditional. Upstream has no reset here at all, which is why an
        # upstream cooldown leaves the state frozen until the daemon exits: level stuck,
        # "charging" after unplug, and (before the batt_cap override rule) a limit that could
        # never fire. That is the rc19 report.
        #
        # No-op when nothing is frozen, and skipped when the Capacity Mask owns the override.
        ${capacity[4]:-false} || [ ! -f $TMPDIR/.dsys-override ] || dsys_batt reset >/dev/null 2>&1 || :

        cooldown=false
        # Reconcile all changed settings in the main loop without another charging-half delay.
        if ${_cdReload:-false} && [ -n "${_cfgStamp-}" ]; then continue; fi
        _nap ${loopDelay[0]}

      else

        # O1: assert a binary limit that the charging branch could not see.
        #
        # STATUS, honestly: this guard has NEVER been observed to fire on hardware, and the condition
        # it exists for has never been demonstrated. It is kept as a cheap backstop, not as a fix for
        # a proven defect, and it should not be described as one.
        #
        # What was actually tried, on a Mi A3 on a 500 mA laptop port: a 300 mA current cap, a 3700 mV
        # voltage cap under a 3928 mV pack, the screen on, and eight busy cores. That drove `acc -i`
        # to report Discharging - but the DAEMON's own is_charging stayed true throughout (every
        # flight.log line tagged Charging), so the ordinary pause path ran and cut input_suspend
        # correctly. An unconditional debug line placed here logged ZERO times across the whole run:
        # this branch was never entered.
        #
        # The original O1 evidence was one grid row sampled 40s after applying limits, which is the
        # same measurement-timing class that produced several false findings in this campaign. The
        # CLI and the daemon can disagree simply because they sample at different moments.
        #
        # Both binary limits live inside `if is_charging`, which is right for the normal case - a
        # pause is a response to current flowing. But a current or voltage cap tight enough to stop
        # the charge makes the pack net-negative, is_charging goes false, and the branch above never
        # runs. Reproduced on an A3 grid row: level 71 with pause 71, pack at 34C with max_temp 32,
        # BOTH limits reached, and the switch left ON because a 381 mA cap had starved the phone.
        #
        # Nothing is overcharged while that holds - nothing is charging at all. The defect is that
        # the hold depends on the throttle instead of on the limit: relax the cap and the pack
        # charges above the limit until a later loop notices.
        #
        # Deliberately a small additive guard, not a re-gating of the block above. That block also
        # does idle-mode avoidance, switch cycling and force_off, all written assuming current is
        # flowing; running it dry would be a much larger change than the window it closes.
        #
        # Four conditions, each load-bearing:
        #   present          - a cable is physically attached. NOT online: an input-cut switch reads
        #                      offline while still plugged. Unplugged must never cut (see bug 2).
        #   limit reached    - the same two terms the charging branch uses, so no second opinion.
        #   not already held - chDisabledByAcc means the switch is ours and already off; re-asserting
        #                      would write a node every loop for no change.
        #   not_charging     - we are in the else branch, so this is true by construction; asserted
        #                      anyway because this guard must never fire against a live charge.
        if present 2>/dev/null && ! ${chDisabledByAcc:-false}            && { mt_reached 2>/dev/null || _ge_pause_cap 2>/dev/null; }; then
          _wlog "O1 guard: binary limit reached while a throttle held the charge; asserting the pause"
          disable_charging || :
        fi

        # A cleared max_charging_current must release the current-limit nodes in THIS branch too.
        # AccA's fast path (acca -s) only rewrites the config - it never calls set_ch_curr - and
        # the existing restore call sites all sit in the charging/cooldown paths, so a user who
        # disabled Charging power control while the daemon held the battery at the limit (the
        # normal resting state) kept the old cap until reboot: config clean, phone still
        # current-limited (field report: "disabled it but it still sticks", capped at 1100 mA).
        # Cheap: set_ch_curr short-circuits on its marker once the defaults are restored.
        [ -n "${maxChargingCurrent[0]-}" ] || [ -f $TMPDIR/.mcc-settling ] || (_accdRelease=true; set_ch_curr - || :)

        # Voltage nodes can drift back to their firmware defaults while battery/status says
        # Discharging. That is ordinary on the Mi A3 even while real input current is flowing, and
        # the old one-sided branch only RELEASED a cleared cap here; it never re-applied a live one.
        # Enforce resolved entries in either charging verdict. Bare intent waits for completed
        # discovery, then its first expansion is persisted exactly once.
        if [ -n "${maxChargingVoltage[0]-}" ]; then
          _mcvBare=false
          { [ -z "${maxChargingVoltage[1]-}" ] || [[ "${maxChargingVoltage[1]-}" = -* ]]; } && _mcvBare=true
          if ! $_mcvBare || [ -f $TMPDIR/.mcv-read ]; then
            set_ch_volt ${maxChargingVoltage[0]} || :
            ! $_mcvBare || . $execDir/write-config.sh own:mcv || :
          fi
        else
          _accdRelease=true; set_ch_volt - || :
        fi

        # rc6 (L1 self-heal): some devices report current_now with an unreliable / rate-dependent
        # sign (e.g. Mi A3: charging reads NEGATIVE at full rate but POSITIVE when tapered near the
        # top), so the current-based status detection can land us in THIS not-charging branch while
        # the battery is actually charging ABOVE the limit -> the cap silently goes UNENFORCED and
        # the battery overshoots. The RAW battery status node IS reliable here, so use it as a
        # backstop TRIGGER: if it says Charging while online and at/above the pause level (debounced
        # one loop), force the pause directly. disable_charging can only STOP charging, never
        # overcharge, so this is always safe -- and it is a no-op on healthy devices, which never
        # reach this branch while genuinely charging above the limit.
        if online && _ge_pause_cap && [ "$(read_status)" = Charging ]; then
          _sh=$(cat $TMPDIR/.statusheal 2>/dev/null || echo 0); _sh=$((_sh + 1)); echo $_sh > $TMPDIR/.statusheal
          [ $_sh -gt 1 ] || batt_cap > $TMPDIR/.statusheal-cap0 2>/dev/null || :
          if [ $_sh -ge 2 ]; then
            disable_charging || :
            force_off
            # rc6 (H1): if forcing the pause repeatedly STILL does not stop charging, no switch on
            # this device holds the limit -- surface it ONCE (mirrors the charging-branch give-up)
            # rather than retrying silently forever.
            # rc4: warn ONLY when the cell has GENUINELY gone past the limit. On bypass/idle SoCs
            # (e.g. OnePlus op_disable_charge) the status node lies "Charging" while the battery
            # actually holds at 0A, which used to trip this give-up even though the switch works.
            # The capacity overshoot is the ground truth (skip the % test in millivolt mode, where
            # capacity[3] > 100).
            if [ $_sh -ge 8 ] && [ ! -f $TMPDIR/.statusheal-gaveup ] \
               && { [ "${capacity[3]:-100}" -gt 100 ] || { _shc0=$(cat $TMPDIR/.statusheal-cap0 2>/dev/null); [ "${_shc0:-0}" -ge "${capacity[3]:-100}" ] 2>/dev/null || _shc0=${capacity[3]:-100}; [ "$(batt_cap)" -ge $(( _shc0 + 2 )) ] 2>/dev/null; }; }; then
              touch $TMPDIR/.statusheal-gaveup
              warn_once_per nostop 21600 "⚠️ ACC: charging did not stop at your ${capacity[3]:-?}% limit; the battery went past it. In AccA, open the config editor and tap 'Find my charging switch'. This device may need a switch ACC does not have yet."
            fi
            _nap ${loopDelay[1]}
            continue
          fi
        else
          rm $TMPDIR/.statusheal $TMPDIR/.statusheal-gaveup $TMPDIR/.statusheal-cap0 2>/dev/null || :
        fi

        [ ! -f $TMPDIR/.capHold ] || _gt_resume_cap || rm -f $TMPDIR/.capHold 2>/dev/null || :
        # rc24: generic (non-Pixel) fresh-plug re-arm -- resume on re-plug without a reboot.
        generic_rearm || :

        # An idle retry must not briefly release a thermal hold or its cooling band.
        if $xIdle && _le_pause_cap && ! _thermal_hold_active; then
          enable_charging
          disable_charging || :
          xIdle=false
          xIdleCount=$((xIdleCount + 1))
        # enable charging under <conditions>
        # A CAPACITY resume must not be gated on a THERMAL threshold that never fired.
        #
        # This read `[ $(temp_now) -le $(( ${temperature[2]} * 10 )) ]`, i.e. "cooler than
        # resume_temp", applied whether or not a thermal pause was ever in force. resume_temp is the
        # RELEASE end of the max_temp hysteresis, not an operating ceiling, so any pack sitting in
        # the ordinary band between resume_temp and max_temp could never take this branch: ACC cut
        # at pause_capacity, the level fell past resume_capacity, and the switch stayed cut until
        # the phone happened to cool.
        #
        # Device-proven on laurus: max_temp 45, resume_temp 39, pause 75, resume 70. Cut at 80%,
        # discharged to 68%, battery/input_suspend still 1 and chDisabledByAcc still true with the
        # cable out. Highest temperature in all 692 flight rows was 43.5 C, so max_temp was never
        # reached and no thermal hold existed to release -- the pack was simply warm.
        #
        # _thermal_hold_active is the exact predicate: true at/above max_temp, and true through the
        # cooling band only once max_temp WAS reached. So the hysteresis is preserved verbatim for a
        # real thermal pause, and a pure capacity pause is no longer held hostage to it. An
        # unreadable sensor answers "no hold" and the release proceeds, which is the same one-sided
        # judgement _temp_hold documents: refusing to release is the dangerous direction.
        elif _le_resume_cap && ! _thermal_hold_active; then
          rm $TMPDIR/.forceoff* 2>/dev/null && sleep ${loopDelay[0]} || :
          _ccResume0=$(cc_now)
          # rc22: the temperature in this branch's own condition was read BEFORE the sleep above,
          # which runs whenever a force-off marker had to be cleared. Re-ask before actually
          # resuming, so no path in the daemon enables charging on a stale reading. The window is
          # narrow here -- the pack would have to cross from resume_temp past max_temp inside one
          # loopDelay -- but a guard on three of four re-enable paths and not the fourth is exactly
          # what made the original "charging resumes above max_temp" report so hard to find.
          _temp_hold || enable_charging
          # rc20: re-apply the charging-current limit IMMEDIATELY on resume. enable_charging
          # writes the switch's ON value, and on a current-class switch that ON value IS the
          # uncapped default (e.g. constant_charge_current_max 3000000 0), so the user's limit
          # was released and only restored on the next loop that reached the charging branch --
          # a multi-second window at full current, which users see as "my 1000 mA limit is
          # ignored every time it resumes" (field report). Idempotent: set_ch_curr skips nodes
          # already at target, so a healthy charge is undisturbed.
          [ ! -f $TMPDIR/.mcc-read ] || [ -z "${maxChargingCurrent[0]-}" ] \
            || (set_ch_curr ${maxChargingCurrent[0]} || :)
          # 6.5.1: below the resume level the intent is unambiguously to CHARGE, so release any
          # stray hard cut from ANY source (a killed test, a prior leak_backstop, an OEM app)
          # right here -- unconditionally, BEFORE the not_charging gate below. The status/current
          # nodes can false-read "charging" while a leftover input_suspend blocks real input (Mi A3:
          # current reads -1.5A while charge_counter stays flat), which made not_charging=false and
          # skipped the rc5 clear -> charging stayed dead until a reboot. enable_charging already put
          # the switch in its ON state, so clearing the cut family here only ever ALLOWS charging.
          # rc13: the release now covers BOTH polarities. A killed switch test (SIGKILLed AMPS/scan,
          # Android 15 phantom-process kills skip every trap) can leave an ENABLE-class node at 0
          # (e.g. battery/charging_enabled) that is not the configured switch -- enable_charging
          # never touches it and the 0-write cut sweep cannot revive it, so the phone sat plugged
          # and Draining until a manual restart (curtana field report). Writing the enable family
          # to 1 here is the same charge-allowing direction; during a hold above resume this code
          # does not run, so a pause is never broken. disable_charging joins the cut list (it was
          # already in the installer's fail-restore sweep, missed here).
          # 6.5.1-rc14 DEEP FIX: IDEMPOTENT revive -- only write a node that is NOT already at its
          # charge-allowing value. Re-writing the same value every loop re-triggers AICL / the
          # charge-pump FSM on fast-charge phones (PPS/PD/VOOC/QC-CP) -> fast charge collapses to the
          # main buck charger and never re-engages ("only slow/normal after ACC"). Read first: a node
          # the firmware drifted to a CUT value (!= target) is still re-armed, so the curtana stray-cut
          # revive is preserved; only redundant same-value pokes are skipped, so a healthy fast charge
          # is never disturbed. (Supersedes the rc14-test counter-gate: reading is more correct -- it
          # also re-arms a drifted node WHILE charging, which the gate skipped, and needs no state file.)
          # rc21: only sweep while a charger is actually attached.
          #
          # These two loops write "allow charging" to every node of their class. With no cable in
          # that achieves NOTHING electrically -- there is no input to allow -- but it is not
          # harmless: on some devices battery/charging_enabled=1 makes the KERNEL report
          # status=Charging with nothing plugged in. Android reads that node, so the system and
          # every third-party app announce charging while the battery icon (which reads the
          # separate */online nodes) correctly shows none. Field report on a fleur: dumpsys showed
          # "status: 2 (CHARGING)" next to "AC powered: false, USB powered: false", and removing
          # ACC fixed it. His resume_capacity was 80 with the battery at 56%, so this branch ran on
          # every single loop, holding the phantom status permanently.
          #
          # enable_charging already gates the same class of write on `present` for exactly this
          # reason (its unplug-blip note); this sweep simply never got the gate. Gating costs
          # nothing real: the stray-cut revive this exists for only matters when a charger is
          # there to be blocked, and the moment one is plugged in the sweep runs as before.
          if present; then
          for _di in */input_suspend */charge_disable */batt_slate_mode */op_disable_charge */disable_charging; do
            [ -w "$_di" ] || continue; [ "$(cat "$_di" 2>/dev/null)" = 0 ] || { _wlog "sweep $_di <- 0 (cut-release)"; echo 0 > "$_di" 2>/dev/null; } || :
          done
          fi
          # rc5 (#7): RESUME-side watchdog, symmetric to the rc19 breach monitor. enable_charging
          # wrote the switch ON value (+ the D8 rerun for current-cap), but on some current-cap
          # switches charging may STILL not restart -- an otherwise SILENT stall. If present and
          # at/below resume but still not_charging after a debounce, re-kick AICL/APSD; on
          # persistence, blacklist + reselect + notify. The first not_charging short-circuits the
          # whole test when charging is healthy, so there is zero latency on the happy path.
          if present && _le_resume_cap && not_charging && sleep ${loopDelay[1]:-9} && present && not_charging; then  # D8: was sleep 2 -- too short; a slow USB-PD switch resuming in 3-8s got falsely counted as failing -> blacklisted. Same ~9s settle as the pause side; the first not_charging still short-circuits with zero latency when healthy.
            # rc(6.4.1): the status node can read "not charging" while the cell IS gaining charge -- a
            # bypass/idle switch holds the battery idle (status is not "Charging" by design) and some ROMs
            # (OPLUS/OnePlus 8 Pro) lag or lie, made worse by a mis-latched polarity. The FUEL GAUGE is the
            # ground truth: if charge_counter climbed over the window, charging genuinely resumed -> this is
            # a FALSE "not resuming", so clear it (no warn, no apsd churn, no reselect). Fail-safe: cc_now=0
            # (node absent / signed) skips the gate, so phones without a usable charge_counter behave as before.
            if [ "${_ccResume0:-0}" -gt 0 ] && [ "$(cc_now)" -gt "$(( _ccResume0 + 1000 ))" ] 2>/dev/null; then
              rm $TMPDIR/.resumefail $TMPDIR/.resumewarned 2>/dev/null || :
            else
            for _di in */input_suspend */charge_disable */batt_slate_mode */op_disable_charge */disable_charging; do
              [ -w "$_di" ] || continue; [ "$(cat "$_di" 2>/dev/null)" = 0 ] || { _wlog "stall $_di <- 0"; echo 0 > "$_di" 2>/dev/null; } || :
            done
            for _en in */charging_enabled */battery_charging_enabled */charge_enabled */charging_enable */enable_charging */enable_charger; do
              [ -w "$_en" ] || continue; [ "$(cat "$_en" 2>/dev/null)" = 1 ] || { _wlog "stall $_en <- 1"; echo 1 > "$_en" 2>/dev/null; } || :
            done
            rekick_charger || :
            rf=$(cat $TMPDIR/.resumefail 2>/dev/null || echo 0); rf=$((rf + 1)); echo $rf > $TMPDIR/.resumefail
            # Same correction as the breach monitor above: this gated on the " --" marker, which an
            # AUTOMATIC selection does not carry, so the only switch class ACC is allowed to replace
            # could never reach the reselect arm below. A SELECTED switch is the condition; the
            # .user-locked test inside is what still protects a manual lock.
            if [ $rf -ge 4 ] && [ -n "${chargingSwitch[0]-}" ]; then
              # rc(6.4.1): tell "switch won't resume" apart from "charger died". If the cable is still
              # PRESENT but */online stayed 0 after the apsd_rerun above, the CHARGER de-negotiated (common
              # on qpnp-smb5 input-cut switches) -- the switch is FINE; only a REPLUG/reboot revives it, and
              # swapping switches just churns a good one. So warn REPLUG and DO NOT blacklist/reselect.
              # rc(6.4.1): these warnings now go through warn_once_per -> SILENT by default (logged to
              # warnings.log) and rate-limited; the protective apsd/blacklist/reselect actions still run.
              # Opt the popups back in with `acc -s warnings=on`.
              if present 2>/dev/null && ! online 2>/dev/null; then
                [ -f $TMPDIR/.resumewarned ] || { touch $TMPDIR/.resumewarned 2>/dev/null || :; warn_once_per resume-replug 1800 "⚠️ ACC: the charger stopped responding (online=0) at your ${capacity[2]:-?}% limit - UNPLUG and REPLUG the cable (or reboot) to resume. Your switch is fine; ACC won't change it."; }
              elif [ "$(cat battery/store_mode 2>/dev/null)" = 1 ]; then
                # Samsung Store Mode holds the pack near 70% in the kernel with every switch ON. SM-A226B:
                # kernel "Not charging" at 70% with ACC holding no cut, store_mode read 1, a write of 0
                # read back 1, and the next boot read 0 and charged to the 80% limit. Blaming or
                # replacing the switch here would discard a working one.
                [ -f $TMPDIR/.resumewarned ] || { touch $TMPDIR/.resumewarned 2>/dev/null || :; warn_once_per resume-store-mode 1800 "⚠️ ACC: Samsung Store Mode is on (battery/store_mode=1). The phone itself stops charging near 70%, below your ${capacity[3]:-?}% limit. ACC cannot turn it off; a reboot cleared it on the phone this was seen on. Your charging switch is fine."; }
              elif [ -f $dataDir/.user-locked ]; then
                # rc8: user-locked switch not resuming -> WARN, never auto-replace (respect the lock).
                [ -f $TMPDIR/.resumewarned ] || { touch $TMPDIR/.resumewarned 2>/dev/null || :; warn_once_per resume-locked 1800 "⚠️ ACC: charging isn't resuming at your ${capacity[2]:-?}% limit with your locked switch. Pick another in AccA - ACC will NOT change a locked switch."; }
              else
                _swText="${chargingSwitch[*]}"
                echo "${_swText% --}" >> $TMPDIR/.sw-blacklist
                warn_once_per resume-reselect 1800 "⚠️ ACC: charging is not resuming at your ${capacity[2]:-?}% limit with '${_swText% --}' - selecting another switch."
                $TMPDIR/acca $config --set charging_switch= 2>/dev/null || :; chargingSwitch=()
                rm $TMPDIR/.resumefail 2>/dev/null || :
              fi
            fi
            fi
          else
            # charging is healthy again -> drop the re-kick stamp too, so the NEXT genuine stall
            # gets its first kick immediately instead of waiting out a stale window.
            rm $TMPDIR/.resumefail $TMPDIR/.resumewarned $TMPDIR/.rekick 2>/dev/null || :
          fi
          # The release above ends the thermal pause. Clearing the latch was left to the charging
          # branch, which only does it once chDisabledByAcc is false, and enable_charging keeps that
          # flag while current has not shown up yet. RMX3370 at 3.5A crossed resume_temp before the
          # next pass and was cut again: ten 20s bursts in twenty minutes at resume_temp.
          mtReached=false
        fi

        # auto-shutdown (rc23c: a function now, so the firmware-limit branch can reach it too).
        # Guarded like the other call site: as a function its return status is the last command's,
        # and a bare non-zero would abort the loop under set -e. Inline it was an `if` compound,
        # which returns 0 when the condition is false, so nothing needed the guard before.
        auto_shutdown || :
        # fix#293 (deep sleep): if genuinely unplugged and no shutdown action is
        # pending, wait much longer (interruptible) so the CPU can deep-sleep instead
        # of polling every ${loopDelay[1]}s. "No action pending" = shutdown_capacity
        # disabled (capacity[0] < 1) OR battery not yet near it (not _le_shutdown_cap);
        # in those cases the normal short nap bought us nothing but wakeups. Plug-in
        # and config edits still break the wait within ~1s (see _nap_idle). Anything
        # actionable (charger present, or at/below the shutdown threshold) keeps the
        # original short nap so shutdown/resume timing is never weakened.
        # rc9: gate the deep-idle nap on present (cable attached), not online -- an input-cut
        # switch holds online=0 while plugged, so a plugged-but-capped device used to enter
        # the 120s deep nap. _nap_idle's present check now breaks it in ~1s, but entering it
        # every loop churns the CPU; present here keeps a plugged device on the clean short nap.
        if ! present && { ! _le_shutdown_cap || [ "${capacity[0]:-0}" -lt 1 ] 2>/dev/null; }; then
          _nap_idle $(_sd_nap)
        elif present 2>/dev/null && _gt_resume_cap 2>/dev/null && [ ! -f $TMPDIR/.minCapMax ]; then
          # rc19 (standby): plugged and holding ABOVE the resume level = the overnight-on-
          # charger state. Nothing needs the 9s cadence until the level drifts down to
          # resume or the cable moves -- take the long fork-free hold (breaks on unplug
          # and config edits within ~1s; see _nap_hold).
          _nap_hold 30
        else
          _nap ${loopDelay[1]}
        fi
      fi
      rm $TMPDIR/.minCapMax 2>/dev/null || :
    done
  }


  force_off() {
    local f=$TMPDIR/.forceoff _pp=$$
    rm $f* 2>/dev/null || :
    $forceOff || return 0
    f=$f.$(date +%s)
    touch $f
    set +x
    # rc6 (B5): also stop if the parent daemon is gone. A SIGKILL skips exxit's flag cleanup,
    # so the tmpfs flag could otherwise orphan this background loop and keep current pinned at 0
    # (no charge) until reboot. kill -0 on the daemon pid ends the loop when the daemon dies.
    while [ -f $f ] && kill -0 $_pp 2>/dev/null && _gt_resume_cap; do
      # Re-read the flag IMMEDIATELY before the write. The guards above are evaluated once per
      # second and _gt_resume_cap reads the fuel gauge, so enable_charging could delete the flag
      # after the loop had already decided to proceed -- and the write that followed turned
      # charging straight back off, about a second after the user turned it on. Re-checking here
      # narrows that to the gap between two adjacent commands.
      [ -f $f ] || break
      flip_sw off || break
      sleep 1
    done &
    set -x
  }


  _cd_due() {
    local t=$(temp_now)
    _ge_cooldown_cap && return 0
    case "$t" in ''|*[!0-9-]*) return 1;; esac
    [ "$t" -ge $(( ${temperature[0]} * 10 )) ] && return 0
    # A running vendor throttle uses the configured resume boundary, avoiding repeated easing
    # and re-entry around cooldown_temp. Ordinary switch cycles keep their existing trigger.
    [ "${1-}" != trigger ] && [ "${_cdthrSet:-0}" != 0 ] && [ -n "${_cdthrT:-}" ] \
      && [ ! -f $TMPDIR/.cdthr-bad ] && [ "$t" -gt $(( ${temperature[2]} * 10 )) ] && _cdthr_live
  }

  _cd_check() {
    # Cooldown stays inside its own loop; safety and delayed resumes cannot wait for the main loop.
    local stamp=
    if [ -n "${config-}" ]; then
      stamp=$(cksum < "$config" 2>/dev/null) || stamp=
      if [ -z "$stamp" ] || [ "$stamp" != "${_cfgStamp-}" ]; then
        _srccfg
        _cdReload=true
        command -v _wlog >/dev/null 2>&1 && _wlog "cooldown: config changed or unreadable; rechecking policy (pause=${capacity[3]}, switch=${chargingSwitch[*]-auto}, fallback=${_cfgFallback:-0})" || :
      fi
    fi
    _resume_check
    _temp_shutdown_check
    if _thermal_hold_active || _ge_pause_cap; then
      [ -n "${pause_capacity+x}" ] || ! _ge_pause_cap 2>/dev/null || _cap_mark
      present && { disable_charging || :; }
      return 1
    fi
    ! ${_cdReload:-false}
  }

  _cd_clock() {
    local rest
    _cdNow=
    { read -r _cdNow rest < /proc/uptime; } 2>/dev/null || return 1
    _cdNow=${_cdNow%.*}
    case $_cdNow in ''|*[!0-9]*) return 1;; esac
  }

  _cd_wait() {
    local _left=$1 _chk=${2:-present} _end= _remaining
    _cdHandoff=false
    case $_left in ''|*[!0-9]*) _left=${loopDelay[0]};; esac
    _cd_clock && _end=$(( _cdNow + _left )) || :
    while :; do
      $_chk || return 1
      _cd_check || return 1
      # A restored fast session must re-enter throttling before the full charge half elapses.
      if [ "$_chk" = present ] && [ -n "$_end" ] && [ -n "${_cdthrN:-}" ] && [ ! -f $TMPDIR/.cdthr-bad ] && _cdthr_live; then
        _cdHandoff=true
        return 0
      fi
      _wl_sync
      _fs_watch
      # Count suspension and sensor work, but never extend a wait on a bad clock.
      if [ -n "$_end" ] && _cd_clock; then
        _remaining=$(( _end - _cdNow ))
        [ "$_remaining" -ge "$_left" ] || _left=$_remaining
      fi
      [ $_left -gt 0 ] || return 0
      if [ $_left -gt 3 ]; then sleep 3; _left=$(( _left - 3 )); else sleep $_left; _left=0; fi
      ${chDisabledByAcc:-false} || flight_rec cd-wait || :
    done
  }

  _cdthr_live() {
    local v=
    { read -r v < /sys/class/oplus_chg/battery/voocchg_ing; } 2>/dev/null || :
    if [ "$v" != 1 ]; then
      v=; { read -r v < /sys/class/power_supply/usb/voltage_now; } 2>/dev/null || :
      case "${v:-x}" in ''|*[!0-9]*) return 1;; esac
      [ "$v" -ge 7000000 ] || return 1
    fi
    _hr_note || :
  }

  _cdthr_rank() {
    case "$1" in 0) echo 0;; [1-7]) echo $(( 8 - $1 ));; *) echo 99;; esac
  }

  _fs_watch() {
    local now k n w g end l=
    # Only the oplus throttle learns from a drop; elsewhere a lower PD voltage is a normal hold.
    [ -n "${_cdthrN:-}" ] || [ -d /sys/class/oplus_chg ] || return 0
    present 2>/dev/null || { _fsT=; _fsD=; _fsWasHv=; return 0; }
    now=$(date +%s)
    if ${chDisabledByAcc:-false}; then _fsP=$now; _fsD=; return 0; fi
    if _fs_hv; then _fsWasHv=1; l=1
    elif [ -z "${_fsWasHv-}" ] && _fs_live; then l=1
    fi
    if [ -n "$l" ]; then
      [ -z "${_fsD-}" ] || _wlog "fast charge dipped for $(( now - _fsD )) s and came back"
      _fsT=$now; _fsD=
      return 0
    fi
    [ -n "${_fsT-}" ] || return 0
    [ -n "${_fsD-}" ] || { _fsD=$now; return 0; }
    g=6
    [ -n "${_fsP-}" ] && [ $(( now - _fsP )) -lt 60 ] && g=30
    [ $(( now - _fsD )) -ge $g ] || return 0
    end=$_fsD; w=$(( _fsT - 10 )); _fsT=; _fsD=; _fsWasHv=
    _hr_learn
    mkdir -p $dataDir/logs 2>/dev/null || :
    { for n in ${_vbusF:-usb/voltage_now} ${_fcNodes:-}; do echo "$n=$(cat $n 2>/dev/null)"; done
      dmesg 2>/dev/null | tail -n 400; } > $dataDir/logs/fs-drop-dmesg.txt 2>/dev/null || :
    if [ $(( now - w )) -gt 130 ]; then
      _wlog "fast charge dropped; last seen live $(( now - w - 10 )) s ago, too long to name a cause"
      return 0
    fi
    k=$(awk -F'\t' -v t=$w -v end=$end '$1>=t && $1<end {print $2}' $TMPDIR/.wrecent 2>/dev/null | sort -u)
    if [ -z "$k" ]; then
      _wlog "fast charge dropped with no ACC write in the $(( end - w )) s before the first observed loss; cause undetermined"
      return 0
    fi
    echo "$k" | while IFS= read -r n; do
      awk -F'\t' -v k="$n" 'BEGIN {OFS="\t"} $2==k {$1++; f=1} {print} END {if (!f) print 1, k}' \
        $dataDir/.fs-learned > $dataDir/.fs-learned.t 2>/dev/null < /dev/null \
        || printf '1\t%s\n' "$n" > $dataDir/.fs-learned.t
      mv -f $dataDir/.fs-learned.t $dataDir/.fs-learned 2>/dev/null || :
      _wlog "fast charge dropped within $(( now - w )) s of: $n (seen $(awk -F'\t' -v k="$n" '$2==k {print $1}' $dataDir/.fs-learned) times on this phone; timing association, cause unconfirmed)"
    done
  }

  _fs_unsafe() {
    [ "$(awk -F'\t' -v k="$1" '$2==k {print $1}' $dataDir/.fs-learned 2>/dev/null)" -ge 2 ] 2>/dev/null
  }

  _fs_proven() {
    present 2>/dev/null || return 0
    awk -F'\t' -v k="$1" 'BEGIN {OFS="\t"} $2==k {if ($1 < 2) $1 = 2; f=1} {print} END {if (!f) print 2, k}' \
      $dataDir/.fs-learned > $dataDir/.fs-learned.t 2>/dev/null < /dev/null \
      || printf '2\t%s\n' "$1" > $dataDir/.fs-learned.t
    mv -f $dataDir/.fs-learned.t $dataDir/.fs-learned 2>/dev/null || :
  }

  _hr_ma() {
    local v f
    v=$(current_now); v=${v#-}
    case "${v:-x}" in *[!0-9]*) return 1;; esac
    f=$(current_factor)
    if [ "$f" = 1000000 ] || { [ -z "$f" ] && [ "$v" -gt 20000 ]; }; then v=$(( v / 1000 )); fi
    echo "$v"
  }

  _hr_note() {
    local v i l s now d r o
    _cd_clock || return 0
    now=$_cdNow
    v=$(volt_now); i=$(_hr_ma) || return 0
    case "${v:-x}" in *[!0-9]*|9999) return 0;; esac
    _hrV=$v; _hrI=$i
    l=; { read -r l < "$_cdthrN"; } 2>/dev/null || :
    case "${l:-x}" in *[!0-9]*) l=;; esac
    if [ -n "$l" ] && [ "$l" = "${_hrLvl-}" ]; then
      if [ $(( now - _hrLvlT )) -ge 5 ]; then
        s=$(awk -v k="$l" '$1==k {print $2}' $dataDir/.cdthr-steps 2>/dev/null)
        case "${s:-x}" in *[!0-9]*) s=-1000;; esac
        if [ $(( i - s )) -gt 100 ]; then
          { awk -v k="$l" '$1!=k' $dataDir/.cdthr-steps 2>/dev/null; echo "$l $i"; } > $dataDir/.cdthr-steps.t \
            && mv -f $dataDir/.cdthr-steps.t $dataDir/.cdthr-steps 2>/dev/null || :
        fi
      fi
    else
      _hrLvl=$l; _hrLvlT=$now
    fi
    if [ -n "${_hrRp-}" ]; then
      set -- $_hrRp
      if [ $(( now - $3 )) -ge 3 ]; then
        d=$(( i - $2 ))
        if [ "${d#-}" -ge 300 ]; then
          r=$(( (v - $1) * 1000 / d ))
          if [ "$r" -ge 20 ] && [ "$r" -le 1000 ]; then
            o=$(cat $dataDir/.cdthr-r 2>/dev/null)
            case "${o:-x}" in *[!0-9]*) :;; *) r=$(( (o + r) / 2 ));; esac
            echo "$r" > $dataDir/.cdthr-r 2>/dev/null || :
          fi
        fi
        _hrRp=
      fi
    fi
    if [ -n "${_hrEaseT-}" ] && [ $(( now - _hrEaseT )) -le 30 ] && [ "$v" -gt "${_hrPeak:-0}" ]; then
      _hrPeak=$v
    fi
  }

  _hr_mark() {
    [ -n "${_hrV-}" ] && _cd_clock || return 0
    _hrRp="$_hrV $_hrI $_cdNow"
    [ "$1" = ease ] || return 0
    _hrEaseT=$_cdNow; _hrPeak=$_hrV
  }

  _cdthr_room() {
    local c r s v i
    c=$(sort -n $dataDir/.cdthr-ceiling 2>/dev/null | head -n 1)
    case "${c:-x}" in *[!0-9]*) return 0;; esac
    v=$(volt_now); i=$(_hr_ma) || return 0
    case "${v:-x}" in *[!0-9]*|9999) return 0;; esac
    r=$(cat $dataDir/.cdthr-r 2>/dev/null)
    case "${r:-x}" in *[!0-9]*) r=150;; esac
    s=$(awk -v k="$1" '$1==k {print $2}' $dataDir/.cdthr-steps 2>/dev/null)
    case "${s:-x}" in *[!0-9]*) s=$(( i + 1000 ));; esac
    [ "$s" -gt "$i" ] || s=$i
    _hrC=$c; _hrPv=$(( v + r * (s - i) / 1000 ))
    [ "$_hrPv" -le $(( c - 20 )) ]
  }

  _cdthr_preset() {
    local c r v n cur l i best= bestI=-1 strong= strongI=
    [ -f $dataDir/.cdthr-preset ] && [ -f $dataDir/.cdthr-steps ] || return 0
    if [ -z "${_cdthrN+x}" ]; then
      _cdthrN=
      for n in /sys/class/oplus_chg/battery/cool_down /sys/devices/virtual/oplus_chg/battery/cool_down; do
        [ -f "$n" ] && [ -w "$n" ] && { _cdthrN=$n; break; }
      done
    fi
    [ -n "$_cdthrN" ] || return 0
    c=$(sort -n $dataDir/.cdthr-ceiling 2>/dev/null | head -n 1)
    case "${c:-x}" in *[!0-9]*) return 0;; esac
    v=$(volt_now)
    case "${v:-x}" in *[!0-9]*|9999) return 0;; esac
    r=$(cat $dataDir/.cdthr-r 2>/dev/null)
    case "${r:-x}" in *[!0-9]*) r=150;; esac
    while read -r l i; do
      case "${l:-x}:${i:-x}" in *[!0-9:]*) continue;; esac
      if [ $(( v + r * i / 1000 )) -le $(( c - 20 )) ] && [ "$i" -gt "$bestI" ]; then best=$l; bestI=$i; fi
      if [ "$l" != 0 ] && { [ -z "$strong" ] || [ "$i" -lt "$strongI" ]; }; then strong=$l; strongI=$i; fi
    done < $dataDir/.cdthr-steps 2>/dev/null
    [ -n "$best" ] || best=$strong
    [ -n "$best" ] || return 0
    cur=; { read -r cur < "$_cdthrN"; } 2>/dev/null || :
    [ "$(_cdthr_rank "${cur:-x}")" -lt "$(_cdthr_rank "$best")" ] || return 0
    _fs_unsafe "cooldown throttle: cool_down <- $best" && return 0
    echo "$best" > "$_cdthrN" 2>/dev/null || return 0
    _cdthrRestore=$cur; _cdthrSet=$best; _cdthrOwned=true
    command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle preset: cool_down <- $best before fast charge starts (cell $v mV, fast-charge ceiling $c mV)" || :
  }

  _cdthr_gone() {
    _cdthr_live && return 1
    sleep 6
    ! _cdthr_live
  }

  _cdthr_why() {
    local r=
    r=$(dmesg 2>/dev/null | tail -n 400 | grep -o 'VOOC_NOTIFY_[A-Z_]*' | tail -n 1)
    command -v _wlog >/dev/null 2>&1 && _wlog "fast charge ended${r:+ (last fast-charge chip message: $r)}" || :
    _hr_learn
  }

  _hr_learn() {
    [ -n "${_hrEaseT-}" ] && _cd_clock && [ $(( _cdNow - _hrEaseT )) -le 30 ] || return 0
    case "${_hrPeak:-x}" in *[!0-9]*) return 0;; esac
    { cat $dataDir/.cdthr-ceiling 2>/dev/null; echo "$_hrPeak"; } | tail -n 3 > $dataDir/.cdthr-ceiling.t \
      && mv -f $dataDir/.cdthr-ceiling.t $dataDir/.cdthr-ceiling 2>/dev/null || :
    command -v _wlog >/dev/null 2>&1 && _wlog "fast charge ended $(( _cdNow - _hrEaseT )) s after ACC eased the throttle: cell peak $_hrPeak mV kept as this phone's fast-charge ceiling" || :
    _hrEaseT=
  }

  _cdthr_release() {
    local v= n= r= t= e= now= restore=${_cdthrRestore:-0}
    [ "${_cdthrSet:-0}" != 0 ] && [ -n "${_cdthrN:-}" ] || { _cdthrSet=0; _cdthrOwned=false; _cdthrRestore=0; _cdthrT=; _cdthrEaseT=; return 0; }
    if [ "${_cdthrOwned:-true}" != true ]; then
      _cdthrSet=0; _cdthrOwned=false; _cdthrRestore=0; _cdthrT=; _cdthrEaseT=
      return 0
    fi
    { read -r v < "$_cdthrN"; } 2>/dev/null || return 0
    case "$v" in ''|*[!0-9]*) return 0;; esac
    if [ "${1-}" != now ] && [ "$v" = "$_cdthrSet" ] && present 2>/dev/null && _cdthr_live; then
      now=$(date +%s)
      [ $(( now - ${_cdthrEaseT:-0} )) -ge ${cdthrSettle:-15} ] 2>/dev/null || return 0
      n=$(( v + 2 ))
      [ "$restore" = 0 ] || [ "$n" -lt "$restore" ] || n=$restore
      if [ "$n" -le 7 ] && _fs_unsafe "cooldown throttle eased: cool_down <- $n"; then
        [ -n "${_cdthrHeld-}" ] || { _cdthrHeld=1; command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle held at $v until this fast charge ends: easing to $n has dropped fast charge on this phone before" || :; }
        return 0
      fi
      t=$n; [ "$n" -le 7 ] || t=$restore
      if ! _cdthr_room "$t"; then
        [ -n "${_cdthrHeld-}" ] || { _cdthrHeld=1; command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle held at $v: easing to $t would put the cell near $_hrPv mV, above the $_hrC mV where fast charge ended on this phone" || :; }
        return 0
      fi
      if [ "$n" -le 7 ]; then
        # A failed step may be a concurrent ROM update; never fall through using the old read.
        echo "$n" > "$_cdthrN" 2>/dev/null || return 0
        # Keep cleanup responsibility even if verification of the accepted write fails.
        _cdthrSet=$n; _cdthrEaseT=$now
        { read -r r < "$_cdthrN"; } 2>/dev/null || return 0
        [ "$r" = "$n" ] || return 0
        command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle eased: cool_down <- $n (was $v)" || :
        _hr_mark ease
        [ "$n" != "$restore" ] || { _cdthrSet=0; _cdthrOwned=false; _cdthrT=; _cdthrEaseT=; }
        return 0
      fi
      if _fs_unsafe "cooldown throttle released: cool_down <- $restore"; then
        [ -n "${_cdthrHeld-}" ] || { _cdthrHeld=1; command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle held at $v until this fast charge ends: releasing it to $restore has dropped fast charge on this phone before" || :; }
        return 0
      fi
      e=1
    fi
    _cdthrHeld=
    if [ "$v" = "$_cdthrSet" ]; then
      echo "$restore" > "$_cdthrN" 2>/dev/null || return 0
      r=; { read -r r < "$_cdthrN"; } 2>/dev/null || :
      [ "$r" = "$restore" ] || return 0
      command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle released: cool_down <- $restore (was $v)" || :
      [ -z "$e" ] || _hr_mark ease
    fi
    _cdthrSet=0; _cdthrOwned=false; _cdthrRestore=0; _cdthrT=; _cdthrEaseT=
    return 0
  }

  _cdthr_cycle() {
    local n v t want left r= f= end= remaining started= span elapsed
    _cd_check || return 1
    if [ -z "${_cdthrN+x}" ]; then
      _cdthrN=
      for n in /sys/class/oplus_chg/battery/cool_down /sys/devices/virtual/oplus_chg/battery/cool_down; do
        [ -f "$n" ] && [ -w "$n" ] && { _cdthrN=$n; break; }
      done
    fi
    [ -n "$_cdthrN" ] && [ ! -f $TMPDIR/.cdthr-bad ] || return 1
    if ! _cdthr_live; then
      [ "${_cdthrSet:-0}" != 0 ] || return 1
      _cdthr_gone && { _cdthr_why; _cdthr_release now; return 1; }
    fi
    t=$(temp_now)
    case "${t:-x}" in ''|*[!0-9-]*) return 1;; esac
    _lt_pause_cap && [ "$t" -lt $(( ${temperature[1]} * 10 )) ] || { _cdthr_release; return 1; }
    want=${_cdthrSet:-0}
    if [ "$want" = 0 ]; then
      want=3
    elif [ -n "${_cdthrT:-}" ] && [ "$t" -ge "$_cdthrT" ] && [ "$t" -ge $(( ${temperature[0]} * 10 )) ]; then
      want=1
    fi
    v=; { read -r v < "$_cdthrN"; } 2>/dev/null || :
    if [ "$(_cdthr_rank "${v:-x}")" -lt "$(_cdthr_rank "$want")" ]; then
      case "$v" in
        [1-7]) if [ "${_cdthrSet:-0}" != 0 ] && [ "$v" != "$_cdthrSet" ] && [ -n "${_cdthrT:-}" ] && [ "$t" -le "$(( ${temperature[2]} * 10 ))" ] && ! _fs_unsafe "cooldown throttle eased: cool_down <- $v" && _cdthr_room "$v"; then
                 command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: phone set cool_down $v at or below recovery temperature - following it" || :
                 want=$v; _cdthrSet=$v; _cdthrOwned=false; f=$v
               fi;;
      esac
    fi
    if [ -z "$f" ] && [ "$(_cdthr_rank "${v:-x}")" -lt "$(_cdthr_rank "$want")" ]; then
      if _fs_unsafe "cooldown throttle: cool_down <- $want"; then
        true > $TMPDIR/.cdthr-bad 2>/dev/null || :
        command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: cool_down <- $want has ended fast charge on this phone before - not using the throttle" || :
        _cdthr_release now
        return 1
      fi
      # Restore only the restriction ACC replaced; a ROM update starts a new ownership interval.
      if [ "${_cdthrOwned:-false}" != true ] || [ "$v" != "${_cdthrSet:-0}" ]; then _cdthrRestore=$v; fi
      if ! echo "$want" > "$_cdthrN" 2>/dev/null; then
        true > $TMPDIR/.cdthr-bad 2>/dev/null || :
        command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: cool_down write failed (requested $want) - using fallback for this plug" || :
        # A rejected tightening must not immediately remove the restriction already in force.
        return 1
      fi
      # The write may succeed even when readback fails; keep ownership for cleanup.
      _cdthrSet=$want; _cdthrOwned=true; _cdthrEaseT=$(date +%s)
      v=; { read -r v < "$_cdthrN"; } 2>/dev/null || :
      [ "$v" = "$want" ] || { true > $TMPDIR/.cdthr-bad; command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: cool_down readback unconfirmed after $want (reads $v) - not using the throttle for this plug" || :; _cdthr_release now; return 1; }
      command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: cool_down <- $want at $((t / 10)).$((t % 10))C (fast charge kept on)" || :
      _hr_mark tight
      sleep 5
      _cd_check || return 1
      if _cdthr_gone; then
        _cdthr_why
        _cdthr_release now
        true > $TMPDIR/.cdthr-bad 2>/dev/null || :
        _fs_proven "cooldown throttle: cool_down <- $want"
        command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: fast charge stayed off for 6 s after cool_down <- $want - released, not using the throttle for this plug" || :
        return 1
      fi
    fi
    # An existing ROM level is still a controller observation, even when no ACC write was needed.
    # Keep that state separate from write ownership so the next warm cycle can tighten it.
    if [ "$v" != "${_cdthrSet:-0}" ]; then
      case "$v" in
        [1-7]) _cdthrSet=$v; _cdthrOwned=false; _cdthrRestore=0
               command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: observing phone level $v at $((t / 10)).$((t % 10))C; ownership=phone" || :;;
      esac
    fi
    _cdthrT=$t
    flight_rec cd-thr || :
    left=$(( ${cooldownRatio[0]:-60} + ${cooldownRatio[1]:-30} ))
    case "$left" in ''|*[!0-9]*) left=90;; esac
    span=$left
    _cd_clock && { started=$_cdNow; end=$(( _cdNow + left )); } || :
    while [ "$left" -gt 0 ]; do
      _cd_check || return 1
      present 2>/dev/null || { _cdthr_release; return 0; }
      _wl_sync
      _fs_watch
      _cdthr_gone && { _cdthr_why; _cdthr_release now; return 0; }
      if [ -n "$end" ] && _cd_clock; then
        remaining=$(( end - _cdNow ))
        [ "$remaining" -ge "$left" ] || left=$remaining
      fi
      [ "$left" -gt 0 ] || break
      if [ "$left" -gt 3 ]; then sleep 3; left=$(( left - 3 )); else sleep "$left"; left=0; fi
      _cd_check || return 1
      flight_rec cd-thr || :
      v=; { read -r v < "$_cdthrN"; } 2>/dev/null || :
      t=$(temp_now)
      # Thermal feedback must not wait for the binary charge/pause cycle duration.
      elapsed=$(( span - left ))
      [ -n "$started" ] && _cd_clock && elapsed=$(( _cdNow - started )) || :
      case "${t:-x}" in
        *[!0-9-]*|'') ;;
        *) if [ "$want" != 1 ] && [ "$elapsed" -ge "${cdthrSettle:-15}" ] \
             && [ "$t" -ge "$_cdthrT" ] && [ "$t" -ge $(( ${temperature[0]} * 10 )) ]; then
             # Re-enter the existing write/readback, unsafe-step and session-loss checks.
             command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: still warm after ${elapsed}s at $((t / 10)).$((t % 10))C - rechecking strength" || :
             return 0
           fi;;
      esac
      [ "$(_cdthr_rank "${v:-x}")" -lt "$(_cdthr_rank "$want")" ] || continue
      case "$v:${t:-x}" in
        [1-7]:*[!0-9-]*|[1-7]:) ;;
        [1-7]:*) if [ "$t" -le "$(( ${temperature[2]} * 10 ))" ] && ! _fs_unsafe "cooldown throttle eased: cool_down <- $v" && _cdthr_room "$v"; then
                   [ "$f" = "$v" ] || { command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: phone set cool_down $v at or below recovery temperature - following it" || :; }
                   f=$v; want=$v; _cdthrSet=$v; _cdthrOwned=false
                   continue
                 fi;;
      esac
      if [ "${_cdthrOwned:-false}" != true ] || [ "$v" != "${_cdthrSet:-0}" ]; then _cdthrRestore=$v; fi
      if echo "$want" > "$_cdthrN" 2>/dev/null; then
        _cdthrSet=$want; _cdthrOwned=true; _cdthrEaseT=$(date +%s)
        n=; { read -r n < "$_cdthrN"; } 2>/dev/null || :
        if [ "$n" = "$want" ]; then
          [ -n "$r" ] || { command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: phone set cool_down $v, restored $want" || :; }
          r=1
          continue
        fi
      fi
      true > $TMPDIR/.cdthr-bad 2>/dev/null || :
      command -v _wlog >/dev/null 2>&1 && _wlog "cooldown throttle: correction to $want unconfirmed - using fallback for this plug" || :
      return 1
    done
    return 0
  }

  fast_session() {
    # rc20-alpha: is a PROPRIETARY fast-charge session live right now (VOOC/SuperDart, Xiaomi
    # HyperCharge/QC tiers, OPLUS fast_chg)? These sessions are fragile one-shot handshakes:
    # a switch toggle or a charge-node poke tears them down and the firmware falls back to
    # 500mA USB until a PHYSICAL replug. Detection is read-only builtin reads of the vendor
    # session nodes (cached list, computed at init). Test hooks: .fcguard-force pretends a
    # session is live (bench testing); .fcguard-off disables the guard entirely (A/B on the
    # tester's phone without reflashing).
    [ ! -f $TMPDIR/.fcguard-off ] && [ ! -f $dataDir/.fcguard-off ] || return 1
    [ ! -f $TMPDIR/.fcguard-force ] || return 0
    _fs_live
  }

  _fs_hv() {
    local _n= _fcv=
    for _n in ${_vbusF:-usb/voltage_now}; do
      _fcv=
      { read -r _fcv < "$_n"; } 2>/dev/null || :
      if [ "${_fcv:-x}" != x ]; then
        case "$_fcv" in
          ''|*[!0-9]*) : ;;
          *) if [ "$(_mv "$_fcv")" -ge "${hvLostMv:-6000}" ] 2>/dev/null; then return 0; fi ;;
        esac
      fi
    done
    return 1
  }

  _fs_live() {
    local _n= _v= _fcv=

    # A NEGOTIATED HIGH VOLTAGE IS ITSELF A LIVE FAST SESSION, on any chipset.
    #
    # Everything below this looks for a vendor session node - quick_charge_type, fast_chg_type,
    # VOOC and friends. That covers the phones those nodes exist on and silently covers nothing
    # else. A Mi A3 has NONE of them: the cached list is empty, the loop below runs zero times,
    # and the guard reported "no fast session" while the phone was sitting on a 7.7V QuickCharge 3
    # contract. So the guard never engaged, cap cycling was free to tear the contract down, and it
    # did - traced from 7712800 uV at the start of a run to a 5V floor by the middle of it, where
    # it stayed. No software path brings it back: apsd_rerun, two rounds of rerun_aicl and ACC's
    # own enable path all failed, and the ICL ratcheted 900000 -> 0 while they tried. Only a
    # physical replug re-negotiates it.
    #
    # USB is 5V until something negotiates otherwise, so anything meaningfully above that IS a
    # negotiated contract - QC, PD, HVDCP, whichever - and every one of them is the fragile,
    # replug-only kind this guard exists to protect. 6V is the threshold: high enough that a 5V
    # supply drifting under load (5.0-5.2V observed) can never trip it, low enough to catch the
    # lowest real step, 9V, with margin.
    #
    # Read-only, one builtin read, no fork. Deliberately BEFORE the vendor loop so it works on the
    # phones that have no vendor node at all - which is most of them.
    _fs_hv && return 0

    for _n in ${_fcNodes:-}; do
      _v=
      { read -r _v < "$_n"; } 2>/dev/null || :
      case "$_n" in
        # alpha2: Xiaomi quick_charge_type idles at 1 on a plain 5V/9V charger -- only the
        # real fast tiers (>=2, HyperCharge/QC pump modes) count as a live session, so the
        # cooldown guard does not engage on an ordinary charge. (Verified on a Redmi Note 9S:
        # qct=1 while on a generic USB-PD brick with the pump never engaged.)
        */quick_charge_type) case "$_v" in ''|0|1|*[!0-9]*) :;; *) return 0;; esac;;
        *) case "$_v" in ''|0|*[!0-9]*) :;; *) return 0;; esac;;
      esac
    done
    return 1
  }


  mt_reached() {
    [ $(temp_now) -ge $(( ${temperature[1]} * 10 )) ] && mtReached=true
  }


  sync_native_limit() {
    # rc21: the blacklist has to reach HERE too. This path writes charge_stop_level /
    # charge_start_level with a raw echo, deliberately (see the idempotency note below), so it
    # never passes through write() and therefore never consulted the crash blacklist. On a Tensor
    # phone that meant blocking the node which had taken the phone down changed nothing: the
    # daemon kept writing it every loop. Device-proven on a Pixel 9a. Refusing to write is the
    # same trade-off the generic path makes, and it is safe in a way a cut switch is not: leaving
    # the firmware levels alone cannot strand the phone not charging, it only means the limit is
    # not held, which the warning says plainly.
    if command -v sw_blacklisted >/dev/null 2>&1 \
      && { sw_blacklisted "$gcsl" || sw_blacklisted "$gcst"; }
    then
      warn_once_per nativeblocked 21600 "ACC: this phone's firmware charge-limit control is on the blocked list, so ACC is not writing it. The limit is NOT being held. Remove it from Blocked settings to use it again."
      return 0
    fi
    # rc20: keep the firmware limit nodes in step with the user's pause/resume capacity.
    # The firmware charges to charge_stop_level, holds idle, and resumes at
    # charge_start_level. Temperature safety: at/above max_temp, force a pause by lowering
    # the stop level to the resume level; it self-restores once the battery cools.
    local stop=${capacity[3]:-80} start=${capacity[2]:-75} t _tl=
    # the firmware nodes are a percentage: clamp to [0..100] so a bad/out-of-range config
    # value can never be written raw to charge_stop_level / charge_start_level.
    case $stop in ''|*[!0-9]*) stop=80;; esac; [ "$stop" -le 100 ] || stop=100
    case $start in ''|*[!0-9]*) start=75;; esac; [ "$start" -le 99 ] || start=99
    # A MILLIVOLT PAUSE IS NOT A PERCENTAGE, AND CLAMPING IT TO 100 DISABLES THE LIMIT.
    #
    # capacity[3] carries two domains: 0-100 is a percentage, 3001-5000 is millivolts (see
    # _ge_pause_cap, which handles both). The clamp above only knows the first, so a config like
    # capacity=(5 101 4100 4200 false) arrived here as stop=4200, failed `-le 100`, and was
    # rewritten to 100 -- charge_stop_level=100 is not a cap at all, it is the firmware's "never
    # pause". A user who asked to stop at 4.2V got no limit whatsoever, silently, on every phone
    # that uses the firmware path.
    #
    # The percentage nodes cannot express a voltage, so do not try to convert one. Drive them off
    # the verdict instead: _ge_pause_cap already measures the millivolt condition against volt_now,
    # and the _ntHot block below already knows how to hold at the present level. Reuse both -- when
    # the pause is in millivolts and the pack is at or above it, hold; otherwise leave the firmware
    # unrestricted and let the next loop re-decide, which is exactly how the thermal clamp behaves.
    _nvPause=false
    case ${capacity[3]-} in
      ''|*[!0-9]*) ;;
      *) [ "${capacity[3]}" -gt 3000 ] 2>/dev/null && [ "${capacity[3]}" -le 5000 ] 2>/dev/null \
           && _nvPause=true || : ;;
    esac
    # A VOLTAGE PAUSE NEEDS HYSTERESIS FOR THE SAME REASON A THERMAL ONE DOES, AND FOR A SHARPER
    # REASON: THE ACT OF PAUSING MOVES THE THING BEING MEASURED.
    #
    # A pack under charge sits well above its resting voltage. Engage on `volt >= pause` alone and
    # the sequence is: charge, cross the threshold, hold -> charging stops -> the voltage sags back
    # under the threshold within seconds -> release -> charge again. Measured on bluejay from the
    # write ledger, with pause=3886mV: the hold fired correctly at 4036mV (stop 48, start 47), and
    # ELEVEN SECONDS later both nodes went back to 100 because the pack had sagged to 3864mV. That
    # is not a limit, it is an oscillator, and every cycle re-triggers the google_charger state
    # machine the idempotent write below exists to protect.
    #
    # capacity[2] is the resume level and is in the SAME millivolt domain, so the config already
    # carries the release threshold. Latch between the two, exactly as _ntHot does for temperature:
    # engage at pause, release only once the pack has fallen to resume. A resume at or above pause
    # could never release, so degrade that to a fixed 100mV band rather than hold charge off forever.
    if $_nvPause; then
      _nvmv=$(volt_now 2>/dev/null) || _nvmv=
      _nvres=${capacity[2]-}
      case ${_nvres:-x} in ''|*[!0-9]*) _nvres=;; esac
      { [ -n "$_nvres" ] && [ "$_nvres" -gt 3000 ] 2>/dev/null && [ "$_nvres" -lt "${capacity[3]}" ] 2>/dev/null; } \
        || _nvres=$(( ${capacity[3]} - 100 ))
      case ${_nvmv:-x} in
        ''|*[!0-9]*) : ;;
        *)
          if [ "$_nvmv" -ge "${capacity[3]}" ] 2>/dev/null; then _nvHeld=1
          elif [ "$_nvmv" -le "$_nvres" ] 2>/dev/null; then _nvHeld=0
          fi
        ;;
      esac
    else
      _nvHeld=0
    fi
    # A FAILED TEMPERATURE READ IS NOT A COLD PACK.
    #
    # This coerced an unreadable node to 0, which is 0.0C, which is at or below every possible
    # resume_temp -- so one sysfs blip anywhere in the cooldown band cleared _ntHot and resumed
    # charging on a pack that was still hot. The generic path never had this hole: it reads through
    # temp_now(), whose fallback is 250 (fail-safe HIGH, forces a pause, never a false release).
    # Here the safe direction is to change NOTHING: hold the latch and wait for a trusted reading.
    t=
    t=$(temperature_now)
    case "${t:-x}" in ''|*[!0-9-]*) t=;; esac
    # rc23: HYSTERESIS. Engage at max_temp, then HOLD until the pack has cooled to resume_temp.
    #
    # This tested max_temp on both edges, so the hold lifted the moment the pack fell one tenth of a
    # degree under the limit. Charging resumed, the pack heated straight back through max_temp, and
    # it paused again -- so the battery sits AT the limit charging in bursts, and any glance at it
    # shows charging at or above the temperature the user set. That is the "still charges above set
    # temperature" report. The comment right below this used to describe the release as "it lifts on
    # its own once the temperature drops back under max_temp", which is the defect written down as
    # if it were the design.
    #
    # resume_temp is temperature[2]. It has always been in the config, it is documented in the
    # README as `temperature=(cooldown_temp max_temp resume_temp shutdown_temp)`, and the generic
    # switch path has always honoured it (`temp_now <= temperature[2]` on its resume branch). Only
    # the firmware-limit path ignored it, which is why this reproduces on a Pixel and not on a
    # phone using a switch.
    _mt=$(( ${temperature[1]:-50} * 10 ))
    _rt=$(( ${temperature[2]:-40} * 10 ))
    # A resume_temp at or above max_temp could never release. Degrade to the old single-threshold
    # behaviour rather than hold the charge off forever on a mis-edited config.
    [ "$_rt" -lt "$_mt" ] 2>/dev/null || _rt=$_mt
    if [ -z "$t" ]; then
      : # unreadable: hold the latch where it is, neither engage nor release
    elif [ "$t" -ge "$_mt" ] 2>/dev/null; then
      _ntHot=1
    elif [ "$t" -le "$_rt" ] 2>/dev/null; then
      _ntHot=0
    fi
    # HB: both latches must survive a daemon restart. They are plain shell variables, so a restart
    # re-initialised them to 0 -- and a restart while the pack was still in the cooldown band, or
    # while a millivolt hold was in force, lifted the firmware clamp until the threshold was
    # crossed again. _iclSave already solves exactly this by persisting to tmpfs; do the same.
    # tmpfs is wiped on reboot, which is correct: a fresh boot re-derives both from a live reading.
    printf '%s' "${_ntHot:-0}" > $TMPDIR/.nthot 2>/dev/null || :
    printf '%s' "${_nvHeld:-0}" > $TMPDIR/.nvheld 2>/dev/null || :
    # A millivolt pause that has been REACHED holds exactly the way a thermal one does: clamp the
    # firmware to the present level so it stops, and let the next loop lift it when volt_now falls
    # back. _ge_pause_cap is the measurement; the block below is the mechanism.
    # NAME THE REASON THE CLAMP FIRED, because the ledger is what a bug report is answered from.
    #
    # The two lines below used to tag the write with "thermal hold" whenever $_tl was non-empty, and
    # $_tl is the BATTERY LEVEL read inside this block - it says nothing about which latch fired. So
    # a millivolt hold was filed as thermal, and the message even printed the battery temperature
    # next to max_temp as though those two numbers had decided it. A bramble report landed with
    # "native charge_stop_level <- 37 (was 40) thermal hold, temp=369 max=500", which reads as a
    # thermal cut at 36.9C against a 50C limit, and the actual cause was a capacity latch on a build
    # that carried one. The same label also VANISHED whenever batt_cap was unreadable, in the middle
    # of a hold that was still in force.
    _hold=
    if [ "${_ntHot:-0}" = 1 ] 2>/dev/null; then
      _hold="thermal hold, temp=$t max=$(( ${temperature[1]:-50} * 10 ))"
    elif $_nvPause && [ "${_nvHeld:-0}" = 1 ]; then
      _hold="millivolt hold, volt=$(volt_now 2>/dev/null) pause=${capacity[3]:-?}"
    fi
    if [ -n "$_hold" ]; then
      # rc22: a thermal pause has to be BELOW the current level to be a pause at all. The firmware
      # charges until level >= charge_stop_level, so clamping stop to start only holds when the pack
      # already sits above start -- and below that it does nothing whatsoever. Measured on a Pixel 6a
      # at 38C against a 37C limit: stop=82, start=70, level=63, still drawing 1.2A with the
      # temperature limit supposedly in force. That is the whole limit silently absent for any
      # battery below its resume level, which is most of a charge.
      # Hold AT the present level instead, with start one point under it so the firmware does not
      # immediately resume. This is recomputed every loop, so as the pack drains the hold follows it
      # down. It lifts when _ntHot clears, which is at resume_temp, not at max_temp -- see the
      # hysteresis note above.
      _tl=$(batt_cap 2>/dev/null)
      case "${_tl:-x}" in ''|*[!0-9]*) _tl=;; esac
      if [ -n "$_tl" ] && [ "$_tl" -lt "$start" ] 2>/dev/null; then
        stop=$_tl
        start=$_tl
        [ "$start" -le 0 ] 2>/dev/null || start=$(( start - 1 ))
      else
        # Already at or above start: clamping stop down to start does hold. Drop start a point too,
        # or stop and start are equal and the firmware resumes the instant the pack loses 1% -- while
        # it is still over max_temp.
        stop=$start
        [ "$start" -le 0 ] 2>/dev/null || start=$(( start - 1 ))
      fi
    fi
    if [ -z "$_hold" ] && ${nativeMargin:-false} && [ "$stop" -le 98 ] 2>/dev/null && present 2>/dev/null; then
      _nmc=$(batt_cap 2>/dev/null)
      case "${_nmc:-x}" in ''|*[!0-9]*) _nmc=;; esac
      if [ -n "$_nmc" ] && [ "$_nmc" -ge "$stop" ] && [ "$(cat $gcsl 2>/dev/null)" = "$(( stop + 1 ))" ] && [ "$(read_status 2>/dev/null)" = Charging ]; then
        nativeMargin=false; _nmc=
        command -v _wlog >/dev/null 2>&1 && _wlog "native stop margin off: charging restarted at ${stop}+1" || :
      fi
      if [ -n "$_nmc" ] && [ "$_nmc" -gt "$start" ] && [ "$(read_status 2>/dev/null)" != Charging ] \
        && { [ "$_nmc" -le "$stop" ] || { [ "$_nmc" = "$(( stop + 1 ))" ] && [ "$(cat $gcsl 2>/dev/null)" = "$_nmc" ]; }; }
      then
        stop=$(( stop + 1 ))
      fi
    fi
    # 6.5.1-rc14 DEEP FIX (Pixel/Tensor fast-charge + wireless): IDEMPOTENT native sync. Only
    # chmod+write a level node that is NOT already at target. Re-writing charge_start_level /
    # charge_stop_level (and the chmod) on EVERY loop re-triggers the google_charger MSC state
    # machine, which also gates the wireless (p9221) path via gcpm -> fast charge collapses and
    # wireless wedges ("hangs at charging", "stays Charging after lifting the phone off"). The
    # rc14 write() idempotency did NOT reach here: this path uses a raw echo, not write(). Reading
    # first is strictly safer -- a node the firmware drifted off target is still re-synced; only
    # redundant same-value pokes are skipped, so a healthy wired/wireless negotiation is never
    # disturbed. The values still change on a config edit, a thermal pause, or firmware drift.
    # rc22: these two writes are the ONLY enforcement a firmware-limit phone ever gets, and until
    # now neither reached the write ledger -- write() logs, a raw echo does not. So on any Pixel the
    # ledger stayed completely empty while the limit was in fact being held, and "no writes" reads
    # as "ACC did nothing". That cost a full diagnostic cycle: a thermal pause was measured holding
    # correctly on bluejay (stop/start driven to 63/62 at 28C against a 27C limit) against an empty
    # ledger. Logged inside the value-differs branches on purpose, so this stays faithful to the
    # ledger's contract -- actual writes only -- and the idempotency above is untouched.
    if [ "$(cat $gcst 2>/dev/null)" = "$start" ]; then :; else
      command -v _wlog >/dev/null 2>&1 && _wlog "native charge_start_level <- $start (was $(cat $gcst 2>/dev/null))${_hold:+ $_hold}" || :
      chmod 0644 $gcst 2>/dev/null || :; echo "$start" > $gcst 2>/dev/null || :
    fi
    if [ "$(cat $gcsl 2>/dev/null)" = "$stop" ]; then
      _nlDrift=0
    else
      command -v _wlog >/dev/null 2>&1 && _wlog "native charge_stop_level <- $stop (was $(cat $gcsl 2>/dev/null))${_hold:+ $_hold}" || :
      chmod 0644 $gcsl 2>/dev/null || :; echo "$stop" > $gcsl 2>/dev/null || :
      # ACC is not the only thing that writes these nodes. Android's Adaptive
      # Charging and Google's Battery Defender manage the same firmware limit,
      # and when two owners disagree each correction re-triggers the
      # google_charger state machine -- the very thing the idempotent write above
      # exists to avoid (it collapses fast charge and wedges the wireless path).
      # A one-off correction is normal: a config edit, a thermal pause, or the
      # firmware settling. A sustained run of them means something else is
      # actively fighting, and the user is the only one who can resolve that.
      # Warning only; the limit itself is still enforced either way.
      _nlDrift=$(( ${_nlDrift:-0} + 1 ))
      if [ "${_nlDrift:-0}" -ge 20 ] 2>/dev/null; then
        _nlDrift=0
        warn_once_per nativedrift 21600 "ACC: something else keeps changing this phone's charge limit, and ACC keeps putting it back. That fight can break fast and wireless charging. Turn off Adaptive Charging (Settings > Battery > Charging optimisation > Standard) and let ACC own the limit." || :
      fi
    fi
    if [ "$(cat $gcst 2>/dev/null)" = "$start" ]; then :; else
      command -v _wlog >/dev/null 2>&1 && _wlog "native charge_start_level <- $start (retried after the stop write)" || :
      chmod 0644 $gcst 2>/dev/null || :; echo "$start" > $gcst 2>/dev/null || :
    fi
  }


  leak_backstop() {
    # 6.5.1: ground-truth overcharge guard for the GENERIC switch path (the native
    # path has native_verify_backstop). batt_cap (coulomb-counted %) stays reliable
    # when the status/current nodes lie, so a cell sitting ABOVE the pause level
    # while plugged means the configured switch is LEAKING -- firmware overrode it
    # (e.g. Mi A3 charge_control_limit, which the PMI632 keeps re-arming to levels
    # that still charge). Engage a reversible hard input cut on a DIFFERENT node
    # than the switch (never fight the switch's own node) and REPORT holding (return
    # 0) so the caller skips the rest of the loop -- otherwise the daemon's own
    # re-arm/resume logic would clear the cut on the very next line and the two
    # would fight (filmed: is=1 then is=0 oscillation). Hysteresis: engage at
    # limit+2, keep holding until the cell drains to the limit or is unplugged.
    # Returns 1 (proceed normally) when the switch holds, below the limit,
    # unplugged, or in millivolt mode (capacity[3] > 100).
    local pause=${capacity[3]:-100} cap n sw0 _lbflip _lbrc _th=false _p _cut _pv _lbi
    sw0="${chargingSwitch[0]-}"
    # A thermal pause the selected switch could not confirm (.pausefail, set by disable_charging)
    # gets the same verified input cut. sweet on USB_PD: battery/charging_enabled stops the main
    # charger only, the bq2597x pump kept -2.7 A flowing from 40.0 to 41.4 C over max_temp 40.
    present && [ -f $TMPDIR/.pausefail ] && _thermal_hold_active && _th=true
    # Millivolt pause or unreadable gauge: only the thermal cut applies, and cap=pause=0 makes the
    # release test below depend on the thermal hold alone.
    if ! { [ "$pause" -le 100 ] 2>/dev/null && cap=$(batt_cap) 2>/dev/null; }; then
      $_th || [ -f $TMPDIR/.leakcut ] || return 1
      cap=0 pause=0
    fi
    if ${chDisabledByAcc:-false}; then _lbBase=${_lbBase:-$cap}; else _lbBase=; fi
    if ! present || { [ "$cap" -le "$pause" ] && ! $_th; }; then
      [ -f $TMPDIR/.leakcut ] && {
        for n in input_suspend charge_disable batt_slate_mode op_disable_charge; do
          case "/$sw0" in */battery/$n) continue;; esac
          [ -w "battery/$n" ] && echo 0 > "battery/$n" 2>/dev/null || :
        done
        while read -r _p _pv; do
          [ -n "$_pv" ] && echo "$_pv" > "$_p" 2>/dev/null || :
        done < $TMPDIR/.leakcut
        rm -f $TMPDIR/.leakcut 2>/dev/null || :
      }
      rm -f $TMPDIR/.leakbad.* $TMPDIR/.leakcands $TMPDIR/.pausefail 2>/dev/null || :
      return 1
    fi
    { [ "$cap" -ge $(( pause + 2 )) ] && { [ -f $TMPDIR/.pausefail ] || { ${chDisabledByAcc:-false} && [ "$cap" -gt "$_lbBase" ]; }; }; } \
      || [ -f $TMPDIR/.leakcut ] || $_th || return 1
    # Offline charging mode: a cut reads as an unplug and powers the phone off (in_charger_mode).
    ! in_charger_mode || return 1
    # rc21: VERIFY the cut before claiming it holds. Writable != working: on an oplus
    # OnePlus 8 the only present candidate is input_suspend, which the firmware re-enables
    # (AMPS grades it "dropped current briefly then firmware RE-ENABLED -> would OVERCHARGE").
    # The old loop wrote it, returned 0 and reported "holding" while the cell kept climbing
    # past the limit, so the backstop silently became a no-op. Now: write, confirm charging
    # actually stopped, and if it did not, revert the node and move on to the next candidate.
    # A node that failed is marked for this boot (tmpfs) so the daemon does not re-write and
    # revert it on every loop; the marks clear with the cut when the cell is back at the limit.
    #
    # Candidates: the battery/* cut family, then this phone's own binary switches from ch-switches
    # (sweet: firmware re-enables input_suspend, and only bq2597x-standalone/charging_enabled stops
    # its USB_PD pump). Each is "node cut-value". The node's previous value goes into .leakcut and is
    # what both the revert and the release write back, so a foreign setting is never overwritten.
    # The node already holding is re-verified; any other node already at its cut value is not ours.
    # Each failed candidate costs a full not_charging wait, so at most 3 new ones per loop: the
    # caller's shutdown_temp check must keep running while a long list is worked through.
    local _k _held= _hpv= _tries=0
    { for n in input_suspend charge_disable batt_slate_mode op_disable_charge; do
        case "/$sw0" in */battery/$n) ;; *) echo "battery/$n 1";; esac
      done
      [ ! -f $TMPDIR/ch-switches ] || awk -v sw=" ${chargingSwitch[*]-} " \
        '!index(sw, " " $1 " ") && NF==3 && (($2=="1"&&$3=="0")||($2=="0"&&$3=="1")) {print $1, $3}' $TMPDIR/ch-switches
    } 2>/dev/null | awk '!s[$1]++' > $TMPDIR/.leakcands
    [ -s $TMPDIR/.leakcut ] && read -r _held _hpv < $TMPDIR/.leakcut || :
    while read -r _p _cut; do
      [ -w "$_p" ] || continue
      _k=$TMPDIR/.leakbad.${_p//\//_}
      [ -f "$_k" ] && continue
      # rc21: this is a RAW write, so it never passed through write()'s blacklist check and the
      # backup cut could seize a node that had already taken the phone down. Device-proven on a
      # Mi A3: seconds after the daemon released and dropped a blocked input_suspend, this loop
      # wrote 1 to it again and left charging cut by a node ACC may no longer touch. Same bypass
      # class as sync_native_limit on Tensor. The release loop above stays unconditional --
      # letting go of a node is always safe, taking one is not.
      if command -v sw_blacklisted >/dev/null 2>&1 && sw_blacklisted "$_p"; then continue; fi
      if [ "$_p" = "$_held" ]; then
        _pv=$_hpv
      else
        _pv=; { read -r _pv < "$_p"; } 2>/dev/null || :
        [ -n "$_pv" ] && [ "$_pv" != "$_cut" ] || continue
      fi
      echo "$_cut" > "$_p" 2>/dev/null
      # not_charging() consumes the global `flip` (flip_sw sets it, the next not_charging
      # eats it). This verification is an ad-hoc probe, NOT part of that handoff, so save
      # and restore it -- otherwise a pending flip context could be swallowed here.
      _lbflip="${flip-}"
      _lbrc=1; for _lbi in 1 2 3 4 5 6 7 8 9 10; do if not_charging; then _lbrc=0; break; fi; sleep 1; done
      flip="$_lbflip"
      if [ $_lbrc -eq 0 ]; then
        echo "$_p $_pv" > $TMPDIR/.leakcut
        if $_th; then
          warn_once_per thermcut 21600 "⚠️ ACC: your charging switch did not stop charging at the ${temperature[1]:-?}°C temperature limit; holding a reversible input cut until the battery cools to ${temperature[2]:-?}°C."
        else
          warn_once_per leakcut 21600 "⚠️ ACC: your charging switch leaked past the ${capacity[3]:-?}% limit; holding a reversible input cut until the battery is back at the limit."
        fi
        return 0
      fi
      echo "$_pv" > "$_p" 2>/dev/null || :
      [ "$_p" != "$_held" ] || rm -f $TMPDIR/.leakcut 2>/dev/null || :
      true > "$_k" 2>/dev/null || :
      warn_once_per "leakbad${_p//\//_}" 21600 "⚠️ ACC: the backup cut '$_p' did not stop charging on this phone (firmware re-enabled it); trying the next one."
      _tries=$(( _tries + 1 )); [ $_tries -lt 3 ] || return 1
    done < $TMPDIR/.leakcands
    return 1
  }


  rekick_charger() {
    # The stall re-kick. This used to be a SECOND implementation of the gate in misc-functions.sh,
    # keeping its own timestamp file and its own interval (300s, against that one's 30s). Neither
    # updated the other's file, so neither could see the other's firings: one path logged
    # "rekick suppressed (181s since last, min 300s)" while the other fired 15 seconds later.
    # Measured on a Mi A3 with no limit configured at all - apsd_rerun going off every 15 to 62
    # seconds, the charger renegotiating each time, and the charge never establishing.
    #
    # That is exactly the failure the 300s gap exists to prevent, described in the comment this
    # replaces: repeated input re-detection collapses a QC/HVDCP handshake back to 5V and the owner
    # sees "my 9V charger only does 5V/2A". The curtana report.
    #
    # So there is one gate now. rekick_usb() owns `acc -sk off`, the interval, the timestamp and the
    # ledger line; this is the stall caller of it. A rate limit split across two counters that
    # cannot see each other is not a rate limit.
    rekick_usb stall
  }


  native_verify_backstop() {
    # 6.5.1: the native %-limit is normally firmware-enforced, but a churned charge session
    # can ignore a retroactive stop write (probe-filmed on bramble). Verify the hold against
    # the FUEL GAUGE (charge_counter climbing = really charging, immune to lying status
    # labels): two consecutive climbing samples while >1% above the stop level -> hold a
    # reversible input cut each loop; restore it at/below the limit or on unplug. No-op on
    # phones without the node or the counter.
    local stop=${capacity[3]:-80} cap cc prev
    # PREFER A CHARGER-OWNED CUT. usb/input_current_max is an input NEGOTIATION node: writing it
    # renegotiates the port, and the restore (`cat .nvb-restore >`) is the same write in reverse,
    # which is the class of write measured dropping a Pixel port to ~100mA. leak_backstop already
    # solves this for the generic path by cutting on battery/input_suspend and friends, so use the
    # same candidates here.
    #
    # The usb/ node is deliberately KEPT as the last resort rather than removed. This backstop is
    # the only thing standing between a Tensor that ignores charge_stop_level and an overcharge
    # (filmed on bramble), so on a phone with no charger-owned cut the old behaviour must remain.
    # Worst case is therefore exactly what shipped; best case is no negotiation write at all.
    #
    # NOT LIVE-PROVEN: this path only runs when the firmware ignores its own stop level, which
    # cannot be provoked on demand. The selection below is unit-tested; the cut itself is not.
    nvb_node=
    if [ -z "${NVB_NODE-}" ]; then
      for _nvbn in input_suspend charge_disable batt_slate_mode op_disable_charge; do
        [ -w "/sys/class/power_supply/battery/$_nvbn" ] || continue
        if command -v sw_blacklisted >/dev/null 2>&1 && sw_blacklisted "battery/$_nvbn"; then continue; fi
        nvb_node=/sys/class/power_supply/battery/$_nvbn; nvb_cut=1; break
      done
    fi
    [ -n "$nvb_node" ] || { nvb_node=${NVB_NODE:-/sys/class/power_supply/usb/input_current_max}; nvb_cut=0; }
    [ -f "$nvb_node" ] || return 0
    cap=$(batt_cap) || return 0
    # AN INPUT CUT IS NOT AN UNPLUG, AND online CANNOT TELL THEM APART.
    #
    # The unplug test below used `! online` unconditionally. The cut this function applies is, by
    # preference, one of input_suspend / charge_disable / batt_slate_mode / op_disable_charge -- and
    # every one of those MASKS */online to 0 while the cable is still in. So the moment the backstop
    # cut, the next loop read `! online` as "the charger went away", restored the node, and charging
    # resumed. The one mechanism standing between a Tensor that ignores charge_stop_level and an
    # overcharge switched itself off one loop after engaging.
    #
    # present() is the right primitive here for exactly the reason it is elsewhere in this file: an
    # input-cut switch zeroes online while present stays 1. Only consult it while OUR cut is in
    # force; with no cut applied, online is still the more responsive signal and is left alone.
    if [ -f $TMPDIR/.nvb-on ] && [ "${nvb_cut:-0}" = 1 ]; then
      _nvbGone=false; present 2>/dev/null || _nvbGone=true
    else
      _nvbGone=false; online 2>/dev/null || _nvbGone=true
    fi
    if [ "$cap" -le $(( stop + 1 )) ] || $_nvbGone; then
      if [ -f $TMPDIR/.nvb-on ]; then
        chmod 0644 "$nvb_node" 2>/dev/null || :
        cat $TMPDIR/.nvb-restore > "$nvb_node" 2>/dev/null || :
        rm -f $TMPDIR/.nvb-on 2>/dev/null || :
      fi
      nvb_count=0; rm -f $TMPDIR/.nvb-cc 2>/dev/null || :
      return 0
    fi
    cc=$(cat ${NVB_CC:-/sys/class/power_supply/battery/charge_counter} 2>/dev/null) || return 0
    case "$cc" in ''|*[!0-9-]*) return 0;; esac
    prev=$(cat $TMPDIR/.nvb-cc 2>/dev/null || echo "")
    echo "$cc" > $TMPDIR/.nvb-cc
    [ -n "$prev" ] || return 0
    if [ "$cc" -gt $(( prev + 2000 )) ] 2>/dev/null; then
      nvb_count=$(( ${nvb_count:-0} + 1 ))
    else
      nvb_count=0; return 0
    fi
    [ ${nvb_count:-0} -ge 2 ] || return 0
    # The saved value is what the node read BEFORE the cut. The fallback when that read fails must
    # match the node's own domain: 0 for a charger-owned 0/1 cut, a high current for the usb
    # ceiling. Writing 2000000 into input_suspend would be garbage, and this file is what the
    # release path pours back in.
    [ -f $TMPDIR/.nvb-on ] || { cat "$nvb_node" > $TMPDIR/.nvb-restore 2>/dev/null       || { [ "${nvb_cut:-0}" = 1 ] && echo 0 > $TMPDIR/.nvb-restore || echo 2000000 > $TMPDIR/.nvb-restore; }; }
    # This cut is deliberate and reversible, so the node stays -- but it must go through write(),
    # which honours the crash blacklist and records the ledger entry. A raw echo here bypassed
    # both, on the one node (usb/input_current_max) most likely to be blacklisted.
    chmod 0644 "$nvb_node" 2>/dev/null || :
    if command -v write >/dev/null 2>&1; then
      write ${nvb_cut:-0} "$nvb_node" 0 && touch $TMPDIR/.nvb-on || :
    else
      echo ${nvb_cut:-0} > "$nvb_node" 2>/dev/null && touch $TMPDIR/.nvb-on || :
    fi
    warn_once_per nvbackstop 21600 "⚠️ ACC: the firmware ignored the native charge limit (still charging past ${capacity[3]:-?}%); holding a reversible input cut until the battery is back at the limit."
  }


  _native_standby_stuck() {
    local g=${ACC_GV_DIR:-$TMPDIR/.debugfs/gvotables} l chg=0 off=0
    if [ "${_nssOk:-}" != 1 ]; then
      [ "${_nssOk:-}" = 0 ] && return 1
      [ -r "$g/MSC_CHG_DISABLE/status" ] || msc_fcc_init >/dev/null 2>&1 || :
      if [ -r "$g/MSC_CHG_DISABLE/status" ] && [ -r "$g/CHARGER_MODE/status" ]; then _nssOk=1; else _nssOk=0; return 1; fi
    fi
    while IFS= read -r l; do
      case "$l" in *' msc_chg en=1 '*) chg=1;; esac
    done < "$g/MSC_CHG_DISABLE/status" 2>/dev/null || :
    [ $chg = 1 ] || return 1
    while IFS= read -r l; do
      case "$l" in *'current='*' v=0 '*|*'current='*' v=0') off=1;; esac
    done < "$g/CHARGER_MODE/status" 2>/dev/null || :
    [ $off = 1 ]
  }


  native_unlatch() {
    # rc23 (stable.6.2): the Tensor google,charger driver LATCHES "stopped" once
    # charge_stop_level is reached and does NOT reliably re-arm at charge_start_level
    # (an upstream Google/Tensor bug -- reproduced on Pixel 6..10 and even with no ACC
    # installed; only a reboot or a write of exactly 100 to charge_stop_level clears it).
    # rc20 delegated resume to that firmware, so after the limit was hit the battery would
    # not resume on re-plug and the user had to REBOOT. Here we detect the latched state
    # and pulse charge_stop_level=100 (the only value that re-arms the FET), then let
    # sync_native_limit restore the real stop on the very next line, so we never linger at
    # 100 (no overshoot). Re-arm only on:
    #   (a) a FRESH plug-in (offline->online this loop) while below the limit -- the user
    #       just connected the charger and expects a top-up to the limit; or
    #   (b) capacity at/below resume_capacity -- where the firmware SHOULD have resumed.
    # NEVER in the steady [resume..pause] idle band (no sawtooth -- hysteresis preserved),
    # and NEVER when the kernel already reports Charging (self-disabling on healthy
    # firmware -- a phone whose driver resumes correctly is left completely untouched).
    # Fail-safe: a spurious pulse can only let the cell charge a little toward the limit
    # that sync_native_limit still enforces -- it can never overcharge or disable the cap.
    # rc24: $freshPlugOnline is computed once per loop by the online-derived plug-transition
    # tracker -- native_unlatch keeps rc23's exact edge, not the present-derived one B1 added for
    # generic_rearm, so a loop that already saw present=1/online=0 does not shrink this window.
    online || { _nssTries=0; return 0; }
    # rc21: skip entirely when the firmware nodes are on the crash blacklist. These two writes are
    # raw echoes, so like sync_native_limit they never pass through write() and never saw the list.
    # A release is normally exempt (a cut is what strands a phone, not a release), but this is not a
    # one-off release: it re-pulses on every fresh plug, so a node that has already taken the phone
    # down would be written again and again. sync_native_limit refuses to re-apply the limit while
    # blacklisted anyway, so the un-latch has nothing left to restore -- pulsing is pure risk with
    # no benefit. Caught on a Pixel 9a, where charge_stop_level moved 75 -> 100 while blocked.
    if command -v sw_blacklisted >/dev/null 2>&1 \
      && { sw_blacklisted "$gcsl" || sw_blacklisted "$gcst"; }
    then
      return 0
    fi
    # RESOLVED 2026-08-04. This was recorded on 2026-07-31 as a KNOWN GAP: "raising pause while the
    # firmware is latched does not resume charging; the phone stays at 0 mA until it drains to
    # resume_capacity". It was misattributed. The daemon was frozen, not the firmware -- on a
    # native-limit phone with allow_idle_above_pcap=false the loop fell through to the generic switch
    # prober and stopped running entirely, so nothing was writing charge_stop_level at all. With that
    # fixed, re-measured at the exact conditions in the original note (pause set equal to the level,
    # then raised): the phone latched, the raise took effect within 25s, and charging resumed at
    # 1.2A without draining to resume. The loop was verified alive throughout.
    #
    # The measurements below (stop=100 alone, stop=100 + start>SOC, bd_clear=1) were all taken
    # against that frozen daemon and prove nothing either way. Kept only as a record of what was
    # tried; do not treat them as evidence about the firmware.
    #
    # Do NOT "fix" this by pulsing charge_stop_level/charge_start_level without testing on
    # hardware first. Measured, with the DAEMON STOPPED so nothing could revert the writes:
    #   stop=100 alone            -> still latched
    #   stop=100 + start=74 (>SOC)-> still latched (charge_counter frozen for 70 s)
    #   bd_clear=1                -> still latched
    # so the "only a write of 100 re-arms the FET" note above is not sufficient on its own, and
    # an attempted fix along those lines was reverted rather than shipped unverified. A physical
    # unplug/replug does clear it, which is why the freshPlug path works. The actual trigger is
    # still unidentified; charging_status=31 and the bd_* Battery Defender block are unexplored.
    # rc22: never pulse while a thermal pause is in force. The pulse below sets charge_stop_level
    # to 100 -- no limit at all -- and then SLEEPS a full loopDelay before sync_native_limit pulls
    # it back. On a pack over max_temp that is a ~10s window of unrestricted charging, and
    # _le_resume_cap is true on every loop while the level sits below resume, so it repeats
    # indefinitely. Measured on a Pixel 6a at 38C against a 37C limit: charge_stop_level read 100
    # and the pack took 913mA for a whole 20s window with the temperature limit supposedly active.
    #
    # An earlier attempt at this guard was reverted on 2026-08-04 after an A/B appeared to show it
    # latching charge_stop_level at its old value. That A/B was confounded: the daemon was frozen in
    # the generic switch prober at the time (see the allow_idle_above_pcap fall-through), so nothing
    # was updating the node in either build -- the "unguarded" comparison only looked healthy
    # because it ran on a freshly restarted daemon. With the freeze fixed the guard cannot starve a
    # raised limit: sync_native_limit runs unconditionally on the line BEFORE native_unlatch every
    # loop, so a config change is already applied by the time this is reached.
    ! _temp_hold || return 0
    # ...AND THE HOLD THIS PULSE WOULD BREAK IS NOT _temp_hold's. The guard above asks a LIVE
    # question -- is the pack at or above max_temp right now -- while the thing it is protecting,
    # sync_native_limit's thermal clamp, is LATCHED: _ntHot sets at max_temp and clears only once
    # the pack has cooled to resume_temp. Through that whole band _temp_hold is false, so this
    # returned early on none of it: the pulse wrote charge_stop_level=100, slept a full loopDelay
    # with no limit at all, and sync_native_limit put the clamp back on the next line. _le_resume_cap
    # is true on every loop while the level sits under resume, so it repeated for the entire cooldown.
    # That is the same ~10s unrestricted window the note above says must never happen, aimed at the
    # wrong signal. Ask the latch itself; sync_native_limit runs on the line BEFORE this every loop,
    # so _ntHot is current, and it is 0 on any phone that never took the thermal path.
    [ "${_ntHot:-0}" != 1 ] || return 0
    # ...AND THE MILLIVOLT LATCH, for exactly the same reason.
    #
    # The guard above was added for _ntHot and stopped there, which left the voltage latch with the
    # identical hole: during an _nvHeld hold this still pulsed charge_stop_level and
    # charge_start_level to 100 and slept a loopDelay with no limit, and sync_native_limit put the
    # clamp back on the next pass. Caught on bluejay from the write ledger during a live 9V run --
    # seven "charge_start_level <- 100 (was 34)" entries inside forty seconds while a millivolt
    # pause was in force. Two latches, one rule: if either says hold, this must not pulse.
    [ "${_nvHeld:-0}" != 1 ] || return 0
    if [ "${_nssTries:-0}" -lt 3 ] && _native_standby_stuck && _le_pause_cap; then
      _nssTries=$(( ${_nssTries:-0} + 1 ))
      command -v _wlog >/dev/null 2>&1 \
        && _wlog "native hold stuck in standby after plug-in (charger input off, running on the battery) - re-arming ($_nssTries/3)" || :
      chmod 0644 $gcsl $gcst 2>/dev/null || :
      echo 100 > $gcsl 2>/dev/null || :
      echo 99 > $gcst 2>/dev/null || :
      local _nsw=0
      while [ $_nsw -lt ${loopDelay[0]:-10} ] && _native_standby_stuck; do sleep 1; _nsw=$((_nsw + 1)); done
      sync_native_limit
      return 0
    fi
    if { $freshPlugOnline && _lt_pause_cap; } || _le_resume_cap; then
      [ "$(read_status)" = Charging ] && return 0 || :
      # rc(6.4-rc2): stop=100 ALONE re-arms the Tensor FET only SLOWLY (1-3 min via the
      # charger state machine + PD renegotiation -- measured on Pixel 9a/tegu, where the
      # cell stayed not-charging for minutes). The firmware resumes immediately when its
      # own condition capacity <= charge_start_level is met, so also raise start_level
      # above the current SOC for the pulse; sync_native_limit restores the real start on
      # the next line, so there is no overshoot and the cap is never disabled.
      chmod 0644 $gcsl $gcst 2>/dev/null || :
      echo 100 > $gcsl 2>/dev/null || :
      echo 99 > $gcst 2>/dev/null || :
      sleep ${loopDelay[0]}
      sync_native_limit
    fi
  }


  native_icl_restore() {
    # rc23: the firmware pause costs the phone its charge speed, permanently, on every cycle.
    #
    # Google's charge_stop_level pause is implemented by zeroing the input-current votes. On
    # resume the firmware re-arms them, but only to the USB default, never back to what it had
    # negotiated. Measured end to end on a Pixel 6a, one ordinary ACC pause/resume:
    #
    #   before pause   main-charger/current_max 3200000   pack 1.08 A
    #   held           main-charger/current_max       0   pack -0.30 A (running off the cell)
    #   after resume   main-charger/current_max  500000   pack  0.30 A
    #
    # and it stays at 500000 until the cable is physically pulled. So a phone that reaches its
    # limit once charges at a third of its speed for the rest of that plug -- overnight, the
    # difference between full and not. Writing the remembered value straight back fixes it in
    # full and holds: 300 mA went to 1250 mA on the write and was still there minutes later.
    #
    # Deliberately narrow, because fighting a charger over its own current limit is how fast
    # charging gets broken:
    #   - one shot per pause, on the hold -> charging edge only. A thermal or PD throttle at any
    #     other moment is the charger's business and is left completely alone.
    #   - the remembered value is whatever the node last read WHILE CHARGING, not a maximum, so
    #     an already-throttled ceiling is restored as it was rather than undone.
    #   - forgotten on unplug, so a strong charger's ceiling is never pinned onto a weaker one
    #     plugged in later.
    #   - only ever raises a vote back to a value that same node held minutes earlier, never
    #     invents one, and never touches the usb/type-C contract (see _iclNodes).
    #
    # The whole cycle is read off THE VOTE, and battery/status is not consulted at all. Two separate
    # measurements say it must not be:
    #   - bluejay reads "Not charging" for a sample at a time while charging perfectly normally, so
    #     a status-keyed hold detector fired on nearly every loop. Zero is the firmware's own pause
    #     signature and it does not flap.
    #   - gating the RESTORE on status deadlocks. The firmware does not always release to 500000;
    #     measured, it released to 100000, and 100 mA against a live screen means the pack keeps
    #     draining, so status stays "Not charging" forever and the restore that would have fixed it
    #     never runs. Filmed on bluejay: vote 100000, charger input 95 mA, pack -130 mA, held there
    #     for the full 96s window. Waiting for "Charging" is waiting for the thing being fixed.
    local n v k cur held=0
    if ! present 2>/dev/null; then _iclSave=; _iclHeld=0; rm -f $TMPDIR/.icl-save 2>/dev/null; return 0; fi
    # rc23e: the remembered ceiling lived ONLY in a shell variable, so a daemon that started while the
    # phone was already held began with an empty _iclSave. The held branch below returns before the
    # learn loop, so on resume there was nothing to restore -- and the learn loop then recorded the
    # COLLAPSED value as the ceiling for the rest of that plug, locking the collapse in for every later
    # cycle. An AccA config edit, `acc -D restart` or `acc -t` while at the limit was enough to do it.
    #
    # $TMPDIR is tmpfs, so this is forgotten at boot, and the unplug branch above deletes it. That is
    # exactly the lifetime the in-memory value already had -- "one plug session" -- minus the accident
    # of which process observed it.
    [ -n "${_iclSave:-}" ] || { _iclSave=$(cat $TMPDIR/.icl-save 2>/dev/null) || _iclSave=; }
    for n in $_iclNodes; do
      v=; { read -r v < "$n"; } 2>/dev/null || :
      [ "${v:-1}" = 0 ] && { held=1; break; }
    done
    [ "$held" = 1 ] && { _iclHeld=1; return 0; }
    if [ "${_iclHeld:-0}" = 1 ] && [ -n "${_iclSave:-}" ]; then
      for k in $_iclSave; do
        n=${k%=*}; v=${k#*=}
        case "${v:-x}" in ''|0|*[!0-9]*) continue;; esac
        cur=; { read -r cur < "$n"; } 2>/dev/null || :
        case "${cur:-x}" in ''|0|*[!0-9]*) continue;; esac
        [ "$cur" -lt "$v" ] 2>/dev/null || continue
        # rc23: honour the crash blacklist, exactly as sync_native_limit does.
        # This restores a remembered vote rather than a configured switch, so it writes with a raw
        # echo and never passes through write() -- which is precisely how it slipped past the
        # blocked list. That is the same hole rc21 closed twice in this file, and it matters more
        # here than usual: AMPS shares this list (its BLF is $dataDir/.acc-compat-blacklist, the
        # file sw_blacklisted reads), so a node AMPS blacklisted after it took the phone down would
        # be refused by every other writer in the module and written anyway by this one.
        # Skipping costs only charge speed. Writing a node that has already downed a phone does not.
        if command -v sw_blacklisted >/dev/null 2>&1 && sw_blacklisted "$n"; then
          warn_once_per iclblocked 21600 "ACC: the charger's input-current node is on the blocked list, so ACC is not restoring it after a firmware pause. Charging may be slower than it should be after the limit is reached. Remove it from Blocked settings to allow it again." || :
          continue
        fi
        chmod 0644 "$n" 2>/dev/null || :
        echo "$v" > "$n" 2>/dev/null || :
        command -v _wlog >/dev/null 2>&1 \
          && _wlog "input current restored ${n#/sys/class/power_supply/} <- $v (firmware resumed it at $cur)" || :
      done
    fi
    _iclHeld=0
    _iclSave=
    for n in $_iclNodes; do
      v=; { read -r v < "$n"; } 2>/dev/null || :
      case "${v:-x}" in ''|0|*[!0-9]*) continue;; esac
      _iclSave="$_iclSave $n=$v"
    done
    printf '%s' "${_iclSave:-}" > $TMPDIR/.icl-save 2>/dev/null || :
  }


  _band_hold() {
    local hp=
    $offMid || return 1
    [ -f $TMPDIR/.minCapMax ] || { read -r hp < $TMPDIR/.capHold && [ "$hp" = "${capacity[3]}" ]; } 2>/dev/null || return 1
    _lt_pause_cap && _gt_resume_cap
  }

  _cap_mark() {
    echo "${capacity[3]}" 2>/dev/null > $TMPDIR/.capHold || :
  }


  _wl_sync() {
    local st=
    if ! ${nativeLimit:-false} && ! ${chDisabledByAcc:-false} && present 2>/dev/null; then
      read -r st < ${battStatus:-battery/status} 2>/dev/null || :
      [ "$st" != Charging ] || { echo "accd 300000000000" 2>/dev/null > /sys/power/wake_lock || :; _wlHeld=true; }
    elif ${_wlHeld:-false}; then
      echo accd 2>/dev/null > /sys/power/wake_unlock || :
      _wlHeld=false
    fi
  }


  generic_rearm() {
    # rc24 (stable.6.3): generic (non-Pixel) counterpart to native_unlatch. Some charging
    # switches (input_suspend, */current_max 0, */charging_enabled 0, etc.) hold their
    # "off" state across an unplug/replug, so after the limit is hit, re-plugging does not
    # resume charging until capacity falls to resume_capacity -- or, on switches that latch,
    # until a REBOOT (the reported Motorola/Qualcomm symptom: stops correctly at the limit,
    # then will not resume on re-plug). On a genuine plug-in (freshPlug) below the limit we
    # re-arm at once via enable_charging, which writes the switch ON value and is itself
    # online-gated. Skipped on the boot loop (.minCapMax present) so it never fights
    # off_mid_charge, and one-shot per plug (freshPlug) so it cannot sawtooth. Native
    # (google,charger) devices use native_unlatch instead and are excluded here.
    $nativeLimit && return 0 || :
    $freshPlug || return 0
    [ ! -f $TMPDIR/.minCapMax ] || return 0
    ! _band_hold || return 0
    _lt_pause_cap || return 0
    # rc22: a fresh plug below the capacity limit is not a reason to charge a pack that is over
    # max_temp. Without this, re-plugging a hot phone re-arms the switch and the thermal pause has
    # to fight it back off on the next loop. See _temp_hold.
    ! _temp_hold || return 0
    # rc24 (B1): was `online || return 0`, which re-asked the question freshPlug had already
    # answered wrongly. enable_charging writes the switch ON value and is safe with no charger:
    # the rc22 release-gate fix removed present() from the flip precisely so an unplugged phone
    # is never left unable to charge. Re-arming with a cable in and online masked is the point.
    present || return 0
    enable_charging
  }


  pause_now() {
    # capacity[3] is lowered IN MEMORY so this pass pauses; the next _srccfg restores the real
    # value from disk. That held while the only caller was the switch path, where write-config.sh
    # runs BEFORE idle_apps_check. rc22c moved idle_apps_check onto the native branch above
    # sync_native_limit, and rc24 then added `. write-config.sh` after it on that same branch --
    # so on a phone with a firmware limit the transient now reaches the writer.
    #
    # write-config.sh publishes  pc=${pause_capacity-${pc-${capacity[3]}}}  and the daemon sets
    # neither pause_capacity nor pc, so it took the overwritten capacity[3] -- the current SOC --
    # and wrote it to disk as the user's pause level. Permanently: the next _srccfg then reloads
    # that as the real config. A Pixel with idleApps matching, on the first expand of mcc or mcv,
    # silently had its limit rewritten to whatever the battery happened to be at.
    #
    # Name the user's real levels for the writer before lowering them. Captured only once per
    # pass -- _srccfg unsets both after every source -- so a second pause_now in the same pass
    # cannot capture the already-lowered value.
    if [ -z "${pause_capacity+x}" ]; then
      pause_capacity=${capacity[3]}
      resume_capacity=${capacity[2]}
    fi
    capacity[3]=$(batt_cap)
    capacity[2]=$((capacity[3] - 5))
    [ ${capacity[2]} -ge 0 ] || capacity[2]=0   # rc5 (#11): clamp resume_capacity >=0 at very low SOC
  }

  # The idleApps probe, defined ONCE and called from both loop paths.
  #
  # It used to be inline inside is_charging(), and that had two consequences, opposite in sign and
  # both wrong.
  #
  # COST: it ran on every pass whether or not a charger was attached, and pause_now cannot do
  # anything without one. `dumpsys activity top` measures about 150ms and 235KB of output per call
  # on a Mi A3. Measured unplugged, screen off, 90s windows: 65 CPU ticks with idleApps set against
  # 51 once gated, about 21% of the daemon's idle cost spent on an answer it could never act on.
  #
  # FUNCTION: on a phone with a firmware charge limit the main loop continues inside the
  # $nativeLimit branch and never reaches is_charging() at all, so the probe never ran. idleApps was
  # accepted, written to config, echoed back by acc -sp, and silently ignored on every Pixel. Same
  # shape as the allowIdleAbovePcap bug rc21 fixed, in the same branch, for the same reason.
  # Measured: gating it changed a Pixel 6a by nothing at all (52,55 -> 55,54), which is what exposed
  # it. Code that never runs cannot cost anything.
  #
  # pause_now only lowers capacity[3]/[2] and touches no switch, so on the native path this works
  # provided it runs BEFORE sync_native_limit writes the level to the firmware.
  idle_apps_check() {
    [ -n "${idleApps[0]-}" ] || return 0
    dumpsys activity top | sed -En 's/(.*ACTIVITY )(.*)(\/.*)/\2/p'       | tail -n 1 | grep -E "$(echo ${idleApps[*]} | sed 's/[ ,][ ,]*/|/g; s/^|//; s/|$//')" >/dev/null \
      && pause_now || :
  }


  # rc21: defensive config load. AccA and `acc -s` publish config.txt atomically,
  # but a TERMINAL user or ANOTHER APP can write it non-atomically - `echo > `,
  # `sed -i`, or a write killed half-way - and leave it TRUNCATED at the instant
  # the daemon sources it. A truncated file is a shell syntax error: a plain
  # `. $config` then either aborts the daemon (device-proven: sustained external
  # writes killed it) or skips a loop's enforcement. Never trust the raw file
  # blindly: source with errors suppressed so a broken file can never abort us,
  # then require a usable capacity array (>=4 fields). If it is missing - a
  # partial/truncated read - fall back to the last KNOWN-GOOD config so
  # enforcement always runs on a complete, consistent config and the limit is
  # never dropped. The good copy is refreshed only when capacity actually changes,
  # so a steady-state loop does no extra work (no per-loop fork; matters for
  # standby). Values that are merely out of range are still coerced by the inline
  # guards elsewhere; this guards the STRUCTURE of the file, not the values.
  # rc21: the FALLBACK needs the same parse test as the config itself. _srccfg used to source
  # .config-good blind, which reopens the exact hole it exists to close: that file is written
  # with `cat $config > .config-good`, so a truncated read, a full /data, or a crash mid-copy
  # leaves a half-written fallback -- and sourcing THAT is a parse error, fatal in mksh, killing
  # the daemon at the moment it is trying to recover. Test it in a throwaway subshell first
  # (exit trap cleared so its abort has no side effects); if even the fallback is unusable, keep
  # whatever config is already in memory rather than abort. Enforcement continues either way.
  # Source a file that is known to parse, without letting its exit status kill the daemon.
  # mksh does NOT honour `|| :` for a failure INSIDE a dot-sourced file: under set -e a config
  # whose last command exits non-zero -- which ordinary applyOnBoot/applyOnPlug rules are -- took
  # the whole daemon down at the dot. Drop errexit across the source only, and restore exactly
  # what was there so a caller that never enabled it is left alone.
  _srcsafe() {
    case $- in
      *e*) set +e; . "$1" 2>/dev/null; set -e;;
      *) . "$1" 2>/dev/null || :;;
    esac
  }

  _srcgood() {
    [ -f $dataDir/.config-good ] || return 0
    # cfg_parses, not `( . file )`. The old test judged the file's EXIT STATUS under set -e, so a
    # known-good config ending in a failing rule read as poisoned and this DELETED it -- throwing
    # away the only fallback, on a file that was fine.
    if cfg_parses $dataDir/.config-good; then
      _srcsafe $dataDir/.config-good
      _cfgFallback=1   # running on the fallback: write-config must not persist it
    else
      rm -f $dataDir/.config-good 2>/dev/null || :   # poisoned: never trust it again
    fi
  }

  # Hand off to a fresh daemon WITHOUT killing ourselves on the way out.
  #
  # $TMPDIR/accd is a symlink to service.sh, and service.sh sources release-lock.sh. `exec` keeps
  # both the PID and the open file descriptors, so the exec'd service.sh still holds OUR flock on
  # fd 4. release-lock.sh finds `flock -n 0` busy, reads the PID out of acc.lock -- which is ours,
  # unchanged by exec -- and SIGTERMs it. The process being restarted kills itself, and the phone
  # is left with no daemon and charging unmanaged.
  #
  # Whether it self-kills is a race, which is why this survived testing: acquire-lock writes the
  # PID just AFTER taking the lock, so if acc.lock still names the previous (dead) daemon the kill
  # is a no-op, release-lock burns two 10s flock timeouts, and the restart works anyway. Twenty
  # seconds of nothing, or a dead daemon, depending on timing.
  #
  # Dropping the lock first makes release-lock's `flock -n 0` succeed, so it skips the kill branch
  # entirely. Its pkill fallback matches accd.sh by full path and cannot match us either, because
  # after the exec our command line is service.sh.
  #
  # Front-ends (acc.sh, acca.sh) do NOT hold the lock, so their `exec $TMPDIR/accd` is correct as
  # it stands: there, release-lock killing the running daemon is the intended behaviour.
  _reexec() {
    flock -u 4 2>/dev/null || :
    exec 4>&- 2>/dev/null || :
    exec $TMPDIR/accd "$@"
  }

  _srccfg() {
    local heldSwitch
    heldSwitch=("${chargingSwitch[@]-}")
    # Capture BEFORE sourcing: a concurrent edit must cause another check, never look loaded.
    _cfgStamp=$(cksum < "$config" 2>/dev/null) || _cfgStamp=
    # Sourcing a config with a SYNTAX error (a truncated / half-written file from a
    # non-atomic external writer -- e.g. an unclosed `capacity=(` left by `echo >`,
    # `sed -i`, or a third-party app killed mid-write) is FATAL in mksh: the parse
    # error aborts the shell and fires the exit trap (exxit) BEFORE `2>/dev/null ||
    # :` can act. A redirect and an `|| :` guard only catch RUNTIME failures; a
    # PARSE-time error is not catchable that way. Confirmed on a Pixel 9a (Tensor,
    # native-limit path): the daemon died right at `. $config` on a config LEFT
    # truncated, xtrace showing 1282:. $config -> exxit. So do not source a file
    # blind. Test that it PARSES in a throwaway subshell first (exit trap cleared so
    # the subshell's own abort has no side effects and never runs exxit); only source
    # it for real in the live shell once it is known well-formed. A broken file thus
    # never reaches the live shell, and we keep enforcing from the last complete
    # config we saw. A usable capacity array has >=4 space-joined fields (shutdown
    # cooldown resume pause [mask]); tested with a case-glob, not `set --`, so the
    # caller's positional params are untouched.
    if cfg_parses $config; then
      _srcsafe $config
      _cfgSwitchLoaded="${chargingSwitch[*]-}"
      _cfgFallback=0   # the real config is loaded again; persisting is safe
      # The config just replaced capacity[], so any pause_now override from the previous pass is
      # gone and the names that shadow it for write-config.sh must go with it -- otherwise the
      # first pass's levels would be republished forever.
      unset pause_capacity resume_capacity 2>/dev/null || :
      case "${capacity[*]-}" in
        *' '*' '*' '*)
          # NEVER cache a throwaway. $config is not always the user's config: `acc -f 90` points the
          # daemon at $TMPDIR/.acc-f-config, and accd itself uses $TMPDIR/.config and $TMPDIR/.cfg. All
          # three parse fine and carry a full capacity array, so this branch happily copied them over
          # the known-good fallback. Device-proven on a Mi A3: after one charge-once to 100,
          #   .config-good  capacity=(5 101 98 100 false)   + the -f restore hook
          # and it STAYED that way after the daemon went back to the real config, because .config-good
          # lives in $dataDir and outlives the tmpfs file it was copied from. The fallback for a config
          # that will not parse had become "charge to 100% with no cooldown, no current cap and no
          # limits" -- the most aggressive profile the module can hold, reached silently and kept
          # across reboots. acc.sh reads the same file when the live config is unreadable.
          #
          # Keyed on the path rather than on -f: the rule is that a file in tmpfs cannot be a persistent
          # fallback, which covers the two daemon temporaries as well. A user running accd on their own
          # persistent config still caches it, as before.
          # Only the CANONICAL config may become the fallback. The old test excluded $TMPDIR,
          # which stops the two daemon temporaries and `acc -f`, but any other persistent path
          # still qualified -- including one carrying the shipped defaults. That is how
          # .config-good came to hold capacity=(5 101 70 75 false) on a phone whose user had
          # set 80: the snapshot meant to protect the config had been taken FROM the defaults,
          # so the safety net restored a setting the user never chose.
          case $config in
            "$dataDir"/config.txt)
              if [ "${capacity[*]}" != "${_cfggood-}" ]; then
                cat $config > $dataDir/.config-good 2>/dev/null || :
                _cfggood="${capacity[*]}"
              fi
            ;;
          esac
        ;;
        *)
          _srcgood
        ;;
      esac
    else
      # config does not even parse -- never source it into the live shell. Fall back
      # to the last complete config; if we have none yet, leave the in-memory config
      # as-is rather than abort.
      _srcgood
    fi
    # Keep the actuator that actually cut power until its release is confirmed. Replacing it
    # during a binary hold would leave the old cut latched and later resume the wrong switch.
    if ! ${nativeLimit:-false} && ${chDisabledByAcc:-false} && [ -n "${heldSwitch[0]-}" ] \
      && [ "${chargingSwitch[*]-}" != "${heldSwitch[*]}" ]; then
      if [ "${_cfgPendingSwitch-unset}" != "${chargingSwitch[*]-}" ]; then
        command -v _wlog >/dev/null 2>&1 && _wlog "switch edit pending release: active=${heldSwitch[*]}, requested=${chargingSwitch[*]-auto}" || :
      fi
      _cfgPendingSwitch="${chargingSwitch[*]-}"
      chargingSwitch=("${heldSwitch[@]}")
    else
      unset _cfgPendingSwitch
    fi
  }

  set_dp() {
    local curr= i= pos=0 neg=0 _force_relatch=0 _c0= _c1= _dpmin=16000
    _srccfg
    [ "${ampFactor:-${ampFactor_:-}}" != 1000 ] || _dpmin=16
    # _srccfg just re-sourced the config, so a chargingSwitch blocked since the last pass (AMPS
    # writes the list mid-run) is back in scope here. Re-check, or the daemon keeps a node the
    # write choke point refuses and holds nothing while reporting nothing.
    command -v _drop_blocked_sw >/dev/null 2>&1 && _drop_blocked_sw || :
    # skip if the status workaround is off or there is no usable current sensor
    { $battStatusWorkaround && [ $currFile != $TMPDIR/.dummy-mcc ]; } || return 0
    # rc6 (L1): latch the discharge polarity ONLY from a CONFIRMED "Charging" status -- that
    # is the one unambiguous moment (we KNOW charging, so the current sign IS the charge
    # direction). The old code ALSO inferred polarity from a non-Charging status; right after a
    # pause-release the status lags the current sign, so it latched the WRONG polarity -> the
    # daemon then read this device's steady +current as Discharging and NEVER enforced the limit
    # (silent overcharge). And _DPOL is cached in .batt-interface.sh, so a plain restart kept the
    # bad value (only --init recomputed it). If not clearly charging this loop, leave _DPOL unset
    # and try again next loop -- never guess from a transient.
    # 6.4.1: once latched, SELF-HEAL a cache that is wrong. Skip the costly 5s re-sample unless
    # a single LARGE, unambiguous live sample taken during confirmed Charging contradicts the
    # cached sign; only then fall through and re-latch. Recovers a _DPOL mis-latched on one
    # phone/Android rev (seen on Pixel / Android 17, where charging read as Discharging) with no
    # per-loop overhead and no flip-flop on noise -- a small current is ignored, so the rc6
    # silent-overcharge guard is preserved.
    if [ -n "${_DPOL-}" ]; then
      curr=$(current_now)
      case ${curr:-x} in ''|x|*[!0-9-]*) return 0;; esac
      [ ${curr#-} -ge "$_dpmin" ] 2>/dev/null || return 0
      if [ "$(cat $battStatus 2>/dev/null)" != Charging ]; then
        # D9: the status node may LIE (the very reason battStatusWorkaround exists). Don't blindly return:
        # only when a large current is present while PLUGGED and the fuel gauge is genuinely RISING
        # (status-independent proof of charging) do we keep checking; otherwise trust status and return.
        # This heals a _DPOL mis-latched on phones whose status never reads "Charging" while charging --
        # the silent-overcharge case the original status-only gate could never recover. Rare path: on a
        # healthy phone status==Charging so this branch (and its sleep) never runs.
        { online 2>/dev/null || present 2>/dev/null; } || return 0
        _c0=$(batt_cap); sleep 3; _c1=$(batt_cap)
        [ "${_c1:-0}" -gt "${_c0:-0}" ] 2>/dev/null || return 0
        curr=$(current_now); case ${curr:-x} in ''|x|*[!0-9-]*) return 0;; esac
        [ ${curr#-} -ge "$_dpmin" ] 2>/dev/null || return 0
      fi
      case "$curr" in
        -*) [ "$_DPOL" = + ] && return 0;;   # negative current, _DPOL=+ (charging is -) -> agrees
        *)  [ "$_DPOL" = - ] && return 0;;   # positive current, _DPOL=- (charging is +) -> agrees
      esac
      # rc13: on MODE-DEPENDENT-sign hardware (dual-path PMIC, curtana: 5V path positive / 9V
      # path negative, both genuinely charging) every contract change would trigger this re-latch
      # and the polarity would flip-flop forever, each latch wrong for the other mode. Once the
      # coulomb arbitration in idle_discharging has proven the sign unstable (marker), stop
      # re-latching: the charge_counter slope owns charge/discharge truth from then on and the
      # cached sign is only a magnitude hint.
      [ ! -f $TMPDIR/.dpol_unstable ] || return 0
      _force_relatch=1
      # a large sample disagrees with the cached polarity during proven charging -> re-latch
    fi
    set +x
    if [ "$(cat $battStatus 2>/dev/null)" = Charging ] || [ "$_force_relatch" = 1 ]; then
      # sample the (noisy) current a few times; require a consistent sign before committing
      for i in 1 2 3 4 5; do
        curr=$(current_now)
        if [ "$curr" != null ] && [ "${curr#-}" -ge "$_dpmin" ]; then
          case "$curr" in -*) neg=$((neg + 1));; *) pos=$((pos + 1));; esac
        fi
        sleep 1
      done
      if   [ $pos -ge 3 ]; then sdp -
      elif [ $neg -ge 3 ]; then sdp +

      fi
    fi
    set -x
  }


  shutdown() {
    # rc21: NEVER power the device off during offline charging. The phone is already off with the
    # cable in, running Android's `charger` binary and showing the battery icon. That path is a
    # last-resort safety net owned by the framework and the kernel: whatever ACC's limits say, a
    # user must always be able to shut the phone down and charge it. Someone who sets resume to
    # 10% and lets the battery run flat depends on exactly this to get the phone back.
    #
    # ACC's shutdown exists to protect a RUNNING system from deep discharge or heat. In charger
    # mode there is no runtime to protect, and the real cutoffs (PMIC low-voltage, kernel thermal)
    # are still in force underneath. So the only thing acting here could do is kill a charge the
    # user deliberately started. Same reasoning and same chokepoint placement as the cut guard in
    # disable_charging: one check inside the function every caller routes through, so no future
    # caller can miss it.
    if command -v in_charger_mode >/dev/null 2>&1 && in_charger_mode; then
      echo "=== $(date '+%Y-%m-%d %H:%M:%S') accd shutdown REFUSED: offline charging mode" \
        >> $dataDir/logs/shutdown-trace.log 2>/dev/null || :
      return 0
    fi
    # rc21: record WHY before acting. Powering the phone off is the most drastic thing this
    # module does, and until now it left no trace at all -- a user whose phone shut down had
    # nothing to look at, and neither did we. Three Mi A3 power-offs were chased through pstore,
    # tombstones and dmesg precisely because this line was silent. The record is written and
    # sync'd BEFORE the power-off so it survives it, and every read is guarded so a failure here
    # can never be the reason the safety shutdown does not happen.
    {
      echo "=== $(date '+%Y-%m-%d %H:%M:%S') accd shutdown"
      echo "    level=$(batt_cap 2>/dev/null) temp=$(temp_now 2>/dev/null) status=$(cat $battStatus 2>/dev/null)"
      echo "    capacity=(${capacity[*]-}) temperature=(${temperature[*]-})"
      echo "    switch=(${chargingSwitch[*]-})"
    } >> $dataDir/logs/shutdown-trace.log 2>/dev/null || :
    sync 2>/dev/null || :
    /system/bin/am start -n android/com.android.internal.app.ShutdownActivity < /dev/null > /dev/null 2>&1 \
      || /system/bin/reboot -p \
      || reboot -p || :
  }


  mask_capacity() {

    is_android || return 0

    local battCap= maskedCap= plug=0 t= lastPlug= lastCap= lastT= n= st= lastSt=

    if ${capacity[4]:-false} && [ ${capacity[3]} -le 100 ] && [ ${capacity[3]:-0} -gt ${capacity[0]:-0} ]; then
      # the && pause>shutdown guard prevents a divide-by-zero in the masked-capacity
      # formula below when pause_capacity == shutdown_capacity.
      # rc19 (standby): change-gated. The three dumpsys writes (plus the calc/awk spawn
      # chain) ran EVERY loop around the clock. Now: plug state on transitions, level when
      # the kernel percent moves, temp on a >=0.3 C move -- and a full re-assert every 20th
      # pass, so an external `dumpsys battery reset` can never leave the mask silently dead.
      # The tmpfs marker (.mask-on) records that BatteryService holds our overrides, so the
      # off-path and the exit trap reset only when something was actually set (a daemon
      # reload can no longer strand a frozen status bar either).
      battCap=$(batt_cap)
      present 2>/dev/null && plug=1 || plug=0
      t=$(temp_now)
      st=$(read_status 2>/dev/null)
      { read -r lastPlug lastCap lastT lastSt < $TMPDIR/.mask-last; } 2>/dev/null || :
      n=; { read -r n < $TMPDIR/.mask-n; } 2>/dev/null || :
      case ${n:-0} in ''|*[!0-9]*) n=0;; esac
      n=$((n + 1))
      if [ $n -ge 20 ] || [ ! -f $TMPDIR/.mask-on ]; then
        lastPlug=; lastCap=; lastT=; lastSt=; n=0
      fi
      echo $n > $TMPDIR/.mask-n 2>/dev/null || :

      if [ ".$plug" != ".$lastPlug" ] || [ ".$battCap" != ".$lastCap" ] || [ ".$st" != ".$lastSt" ] \
        || [ $(( t - ${lastT:-99999} )) -ge 3 ] 2>/dev/null || [ $(( ${lastT:-99999} - t )) -ge 3 ] 2>/dev/null
      then
        if [ ${capacity[0]} -le 0 ]; then
          maskedCap=$(calc $battCap \* 100 / ${capacity[3]} | xargs printf %.f)
        else
          maskedCap=$(calc "($battCap - ${capacity[0]}) * 100 / (${capacity[3]} - ${capacity[0]})" | xargs printf %.f)
        fi

        [ $maskedCap -le 100 ] || maskedCap=100
        [ $maskedCap -ge 2 ] || maskedCap=2

        # rc18: the spoofed plug state follows the PHYSICAL cable (present/online), not isCharging.
        # isCharging mis-reads on inverted-polarity / bypass phones (charging reads negative; a bypass
        # switch reports status=Charging while the battery is idle), so after an unplug the daemon kept
        # writing 'set ac 1' and the status bar froze on 'charging' (the mask uses dumpsys battery set,
        # which stops Android's own battery updates). present() is the physical truth, and during a
        # cooldown pause the cable is still attached, so it correctly stays 'plugged'.
        [ $plug = 1 ] && dsys_batt set ac 1 || dsys_batt unplug
        dsys_batt set level $maskedCap
        dsys_batt set temp $t
        case "$st" in
          Charging) dsys_batt set status 2;;
          Discharging) if [ $plug = 1 ] && [ $maskedCap -ge 100 ]; then dsys_batt set status 5; else dsys_batt set status 3; fi;;
          Idle|Not*) if [ $plug = 1 ] && [ $maskedCap -ge 100 ]; then dsys_batt set status 5; else dsys_batt set status 4; fi;;
          Full) dsys_batt set status 5;;
        esac
        touch $TMPDIR/.mask-on 2>/dev/null || :
        echo "$plug $battCap $t $st" > $TMPDIR/.mask-last 2>/dev/null || :
      fi

    else
      # rc19: with the mask OFF this used to fire `dumpsys battery reset` every loop,
      # forever, to clear overrides that were never set. Reset once on the on->off
      # transition, then do nothing at all.
      # rc20 CRITICAL: gate on .dsys-override (set by dsys_batt for ANY set/unplug), not on
      # the mask marker. The cooldown cycle freezes Android's battery state too, and gating
      # on the mask alone left that freeze permanent - level stuck, "charging" shown after
      # unplug, and the limit unable to fire (overcharge). This restores the pre-rc19
      # guarantee (Android is always un-frozen when the mask is off) while keeping rc19's
      # drain fix: with nothing frozen there is no marker, so no dumpsys call at all.
      if [ -f $TMPDIR/.dsys-override ]; then
        dsys_batt reset >/dev/null
        rm -f $TMPDIR/.mask-on $TMPDIR/.mask-last $TMPDIR/.mask-n 2>/dev/null || :
      fi
    fi
  }


  # load generic functions
  . $execDir/misc-functions.sh


  # ENSURE THE LOG DIRECTORY HERE - the first point where $dataDir exists and nothing has had a
  # chance to branch away yet.
  #
  # mkdir -p $dataDir/logs runs only under _INIT, and that block ends with `exec $0 $args`,
  # re-execing WITHOUT -i, so the daemon proper never runs it; service.sh, the boot path, passes
  # no -i either. A boot with the directory missing therefore never recreates it, every flight
  # write is `>> ... 2>/dev/null || :`, and the recorder dies SILENTLY and PERMANENTLY - no
  # heartbeat, no charge-decision history, no shutdown trace. It is the one log this project
  # treats as the honest signal that a daemon is looping, and every liveness check reads it.
  #
  # Two earlier placements were not early enough, and the reason is worth keeping: with no
  # chargingSwitch configured the daemon goes into switch selection, which is 35 one-second
  # iterations per candidate and runs BEFORE ctrl_charging. Measured on a Mi A3 in that state,
  # `ctrl_charging` never appeared in the daemon trace at all, so neither a guard inside
  # flight_rec nor one at the top of ctrl_charging ever executed, and the directory stayed absent
  # for the whole selection. dataDir is defined by misc-functions.sh, so this is the earliest
  # point that can work.
  [ -d "$dataDir/logs" ] || mkdir -p "$dataDir/logs" 2>/dev/null || :


  # rc21: a CONFIGURED switch bypasses the candidate list entirely, so blocking the node you
  # are currently using had no effect: the daemon kept flipping it. Drop it back to automatic
  # instead of refusing the writes -- refusing them would also block enable_charging from
  # turning charging back ON, which is how a phone ends up stuck not charging. Cleared here,
  # the auto-locker picks a candidate that is not blocked, and if none exists the breach
  # monitor says the limit is not held rather than pretending it is.
  # This ran here in the first cut, which was ~80 lines BEFORE `_srccfg` loads the config that
  # defines chargingSwitch. ${chargingSwitch[0]-} was therefore always empty, the guard below
  # short-circuited, and the whole feature was dead: device-proven on a Mi A3, where a blocked
  # configured switch stayed in config.txt across two reboots with no warning ever logged.
  # It is a function now, called after the config load and again every loop, because AMPS
  # writes the blacklist WHILE the daemon is running -- that is exactly when a node gets
  # blocked -- and a once-at-init check can never see it. Costs nothing when nothing is
  # blocked: sw_blacklisted returns on the first [ -s ] with no fork.
  _drop_blocked_sw() {
    command -v sw_blacklisted >/dev/null 2>&1 || return 0
    if [ -z "${chargingSwitch[0]-}" ]; then
      # Auto fan-out leaves the config empty, so the node actually holding the cut is named only
      # by .last-good-switch and the release below was unreachable: a switch blacklisted while it
      # held the cut stranded the phone NOT CHARGING. Device-proven on a moto g64 5G -
      # en_power_path left at 0 for 3.5h while chDisabledByAcc reported false.
      local _lgs="$(cat $dataDir/.last-good-switch 2>/dev/null)"
      [ -n "$_lgs" ] || return 0
      set -- $_lgs
      sw_blacklisted "${1:-}" || return 0
      # ONCE, and never again. The configured-switch path below can repeat safely because it
      # clears the config right after; here the config is ALREADY empty, so nothing would stop
      # this from re-writing a blacklisted node every loop - and a node reaches that list by
      # taking a phone DOWN. write() cannot dedupe it either: the moto flag ABI is unreadable,
      # so the idempotent read-back never matches and every loop would be a real write.
      local _lgm=$dataDir/.bl-released-${1##*/}
      [ ! -f "$_lgm" ] || return 0
      true > "$_lgm" 2>/dev/null || :
      warn_once_per swblocked 21600 "ACC: the charging switch (${1##*/}) is on the blocked list. It was released once so the phone can charge; ACC will pick another. Remove it from Blocked settings to use it again." || :
      ( chargingSwitch=($_lgs); _BLRELEASE=1; flip_sw on ) >/dev/null 2>&1 || :
      return 0
    fi
    sw_blacklisted "${chargingSwitch[0]}" || return 0
    warn_once_per swblocked 21600 "ACC: your selected charging switch (${chargingSwitch[0]##*/}) is on the blocked list, so it is not being used. ACC will pick another. Remove it from Blocked settings to use it again."
    # Release it ONCE before letting go, so a switch blocked while it was holding a cut cannot
    # leave the phone unable to charge. After this the node is never written again. The marker is
    # shared with the empty-config path above: this branch clears chargingSwitch on its way out,
    # so without it the next pass would fall into that path and release the same node a second
    # time - and a node is on this list because it took a phone DOWN.
    true > $dataDir/.bl-released-${chargingSwitch[0]##*/} 2>/dev/null || :
    _BLRELEASE=1 flip_sw on >/dev/null 2>&1 || :
    unset _BLRELEASE
    # Recheck the disk switch under the writer lock; a newer user choice may no longer be blocked.
    ( charging_switch=; . "$execDir/write-config.sh" drop:s ) || :
    _srccfg
    if [ -n "${chargingSwitch[0]-}" ] && sw_blacklisted "${chargingSwitch[0]}"; then
      warn_once_per swblockedcfg 21600 "ACC: could not clear the blocked charging switch from the config. The limit is NOT being held. Remove it from Blocked settings, or run: acc -s charging_switch=" || :
      chargingSwitch=()
    fi
  }

  xIdle=false
  xIdleCount=0
  chDisabledByAcc=false
  chgStatusCode=""
  cooldown=false
  dischgStatusCode=""
  export isAccd=true   # D7: export so the daemon's own `acca --set` subprocesses are recognized as daemon-originated (write-config must not clear a user lock on a daemon write)
  # rc19 (standby): wake fifo. Every nap ticks on a timed builtin read of this fifo (zero
  # forks per second, replacing sleep+stat spawns); writing anything to $TMPDIR/.wake wakes
  # the daemon instantly (future front-end nudge). Survives the exec-reload (fd 9 inherited;
  # the -p guard skips a re-mkfifo). Falls back to sleep ticks if mkfifo is unavailable.
  # rc20 CRITICAL (clean slate): un-freeze Android's battery state ONCE at daemon start,
  # unconditionally. A marker only covers freezes THIS daemon caused - it cannot know about
  # one inherited from a previous version (rc19 froze via the cooldown cycle and left no
  # marker, so an upgrade would stay frozen forever: level stuck, "charging" after unplug,
  # limit unable to fire), nor one left by a third-party app or a SIGKILLed switch test.
  # One dumpsys per daemon start is free; from here the marker keeps the loop silent.
  dsys_batt reset >/dev/null 2>&1 || :
  rm -f $TMPDIR/.dsys-override $TMPDIR/.mask-on $TMPDIR/.mask-last $TMPDIR/.mask-n 2>/dev/null || :

  # Resolve the supply-contract nodes ONCE. The flight recorder reads them every loop, so they must
  # be plain paths by then: a glob or a probe per loop is exactly the per-loop fork cost rc19 removed.
  # Pick the online supply that reports a voltage, skipping the gauges - the same rule used elsewhere
  # for choosing a real supply rather than the battery itself.
  _psVolt=; _psIcl=; _psType=
  for _pd in /sys/class/power_supply/*; do
    case "${_pd##*/}" in battery|bms|maxfg|*fuelgauge*) continue;; esac
    [ -f "$_pd/voltage_now" ] || continue
    _psVolt=$_pd/voltage_now
    [ -f "$_pd/current_max" ] && _psIcl=$_pd/current_max
    for _tn in real_type usb_type type; do
      [ -f "$_pd/$_tn" ] && { _psType=$_pd/$_tn; break; }
    done
    # usb is the one that carries the negotiated contract on every phone seen so far; prefer it but
    # accept whatever else exists rather than logging nothing.
    case "${_pd##*/}" in usb) break;; esac
  done

  # rc23: the CHARGER-side input-current vote, for native_icl_restore. _psIcl above resolves to one
  # node and prefers usb, but usb's is not the vote that gates the pack: on a Pixel 6a
  # usb/current_max sat at the 500000 SDP default the whole time while main-charger/current_max
  # carried the real 3200000 ceiling.
  #
  # The allow-list is deliberate, and it is the narrow one. usb, tcpm*, pc_port and the type-C port
  # supplies carry the NEGOTIATED contract, not a vote, and writing one renegotiates the link:
  # measured on bluejay, a single write to usb/current_max dropped the port to 100000 -- 100 mA,
  # unconfigured -- and charging stopped until it was written back. dc is the wireless input and the
  # firmware restores it correctly on its own. Neither is ours to touch. The battery and the gauges
  # are excluded on top of that: their current_max is a battery-side FCC, a different quantity.
  _iclNodes=
  for _pd in /sys/class/power_supply/*; do
    case "${_pd##*/}" in main|main-charger|mainchg|charger|gccd|bbc) :;; *) continue;; esac
    [ -f "$_pd/current_max" ] && _iclNodes="$_iclNodes $_pd/current_max"
  done

  hasWakeFifo=false
  [ -p $TMPDIR/.wake ] || mkfifo $TMPDIR/.wake 2>/dev/null || :
  if [ -p $TMPDIR/.wake ]; then
    { exec 9<>$TMPDIR/.wake; } 2>/dev/null && hasWakeFifo=true || hasWakeFifo=false
  fi
  # rc20-alpha: proprietary fast-charge session nodes (see fast_session). Computed once; a
  # phone without any of these never pays more than this one init scan.
  # LIVE-SESSION indicators only. Each one below was observed in a field report MOVING with the
  # session (voocchg_ing 1->0 and fast_chg_type 20->0 the moment charging stopped), or carrying a
  # session tier (quick_charge_type). `fastcharge_mode` is deliberately NOT here: it read 0 on a
  # Xiaomi that was actively charging, so there is no evidence it reports a live session, and on
  # several ROMs a node by that name is a user-facing "fast charge" SETTING. Treating a setting as
  # a session would skip cooldown for everyone who ticked that box - a silent behaviour change on
  # phones with no fast-charge problem at all. Leaving it out cannot cost anything: the confirmed
  # fix works through the three below.
  _fcNodes=
  for _fn in usb/quick_charge_type \
    /sys/class/oplus_chg/battery/voocchg_ing /sys/class/oplus_chg/usb/fast_chg_type; do
    [ -f "$_fn" ] && _fcNodes="$_fcNodes $_fn"
  done
  mtReached=false
  # native thermal hold latch. Deliberately initialised HERE, outside the loop: the reset next to
  # `xIdle=false` runs on every charging pass, and a latch cleared every pass is not a latch.
  # Restored from tmpfs, not assumed 0: a restart mid-hold must not lift the firmware clamp.
  _ntHot=$(cat $TMPDIR/.nthot 2>/dev/null || echo 0)
  case ${_ntHot:-x} in ''|*[!0-9]*) _ntHot=0;; esac
  # native millivolt-pause latch, same reasoning and the same scope as _ntHot above.
  _nvHeld=$(cat $TMPDIR/.nvheld 2>/dev/null || echo 0)
  case ${_nvHeld:-x} in ''|*[!0-9]*) _nvHeld=0;; esac
  resetBattStatsOnPlug=false
  resetBattStatsOnUnplug=false
  restrictCurr=false
  shutdownWarnings=true
  unsolicitedResumes=0
  wasOnline=false  # rc23: native_unlatch plug-transition tracker, online-derived (false at
                   # start so a latched-from-before state is recovered on the first loop)
  wasPresent=false # rc24 (B1): generic_rearm/aim-high plug-transition tracker, present-derived --
                   # see the per-loop block above for why native_unlatch needs the separate edge
  versionCode=$(sed -n s/versionCode=//p $execDir/module.prop 2>/dev/null || :)


  if [ "${1:-y}" = -x ]; then
    log=/sdcard/Download/accd-${device}.log
    persistLog=true
    shift
  else
    log=$TMPDIR/accd-${device}.log
    persistLog=false
  fi


  # verbose
  [ -z "${LINENO-}" ] || export PS4='$LINENO: '
  echo "###$(date)###" >> $log
  # Per-plug state cannot survive a daemon stop; the first loop re-latches a live HV contract.
  rm -f $TMPDIR/.hvcontract $TMPDIR/.hvpeak $TMPDIR/.hvkicked $TMPDIR/.hvaim \
    $TMPDIR/.hvfloor $TMPDIR/.hvlost $TMPDIR/.hvrecover $TMPDIR/.hvzero 2>/dev/null || :
  sawUnplug=false

  exec >> $log 2>&1
  set -x


  misc_stuff "${1-}"
  . $execDir/oem-custom.sh
  _srccfg   # rc21: parse-safe load. A truncated/half-written external config can never abort init now -- _srccfg test-parses in a subshell and falls back to last-good (values coerced below)

  # rc21: settings that are legal, get applied exactly as asked, and then quietly cost the user
  # something they never connected to the setting. Both come from real reports where the person
  # could not have worked it out: nothing in ACC or the app said a word. Warnings only -- no
  # value is changed, no behaviour is altered, and warn_once_per keeps them to once a day.
  config_sanity() {
    # --- a charge-voltage cap far below the cell's own maximum wrecks the fuel gauge ---
    # A gauge re-anchors its charge estimate when the cell reaches termination voltage. Capped
    # well below that it never terminates, never re-anchors, and its reading drifts upward with
    # nothing to correct it. Pixel 3a, capped 3900 against a recorded 4200: the gauge claimed 78%
    # while the coulomb counter said 47% and the cell sat at 3.71 V -- reported as "the indicator
    # is stuck above my limit", which is what an over-reading gauge looks like near a cap.
    # The original is not guessed: set_ch_volt records it in the entry as node::capped::original.
    _mv="${maxChargingVoltage[0]-}"
    case ${_mv:-x} in ''|x|*[!0-9]*) _mv="";; esac
    if [ -n "$_mv" ] && [ -n "${maxChargingVoltage[1]-}" ]; then
      _orig="${maxChargingVoltage[1]##*::}"
      case ${_orig:-x} in ''|x|*[!0-9]*) _orig="";; esac
      if [ -n "$_orig" ]; then
        [ "$_orig" -ge 100000 ] 2>/dev/null && _orig=$(( _orig / 1000 ))   # uV entries -> mV
        if [ "$_orig" -gt 0 ] 2>/dev/null && [ "$_mv" -le $(( _orig - 200 )) ] 2>/dev/null; then
          warn_once_per mcvgauge 86400 "ACC: your charging voltage limit (${_mv} mV) is well below this battery's ${_orig} mV. Charging works, but the battery percentage will slowly drift and stop matching reality, because the gauge only recalibrates at a full charge it can now never reach. Raise it toward ${_orig} if the percentage looks wrong." || :
        fi
      fi
    fi

    # --- a pause/resume window only a point or two wide re-arms the charger constantly ---
    # Every resume is a charger re-negotiation, and on many phones that is an audible plug-in
    # chime. Pixel 4a 5G at 40/38 reported it as an occasional blip while sitting at the limit
    # in bypass. Nothing is wrong with the setting; it just costs a re-arm every couple of points.
    _res="${capacity[2]-}"; _pau="${capacity[3]-}"
    case ${_res:-x}${_pau:-x} in *[!0-9]*) _res=""; _pau="";; esac
    if [ -n "$_res" ] && [ -n "$_pau" ] && [ "$_pau" -le 100 ] 2>/dev/null \
      && [ $(( _pau - _res )) -le 3 ] 2>/dev/null && [ $(( _pau - _res )) -ge 0 ] 2>/dev/null
    then
      warn_once_per narrowwindow 86400 "ACC: your resume (${_res}%) and limit (${_pau}%) are only $(( _pau - _res )) apart. The charger re-starts every time the battery drops that far, which some phones announce with the plug-in sound. Lowering resume to about $(( _pau - 8 ))% makes it far less frequent." || :
    fi
  }
  config_sanity || :
  _drop_blocked_sw   # rc21: must run AFTER the config load; chargingSwitch does not exist before this
  currentWorkaround0=$currentWorkaround

  # rc20: NATIVE Pixel/Tensor firmware charge limit. When google,charger exposes the
  # charge_stop_level + charge_start_level pair, the FIRMWARE holds at the stop level and
  # resumes at the start level (confirmed on Pixel 9a: holds idle at the limit, no
  # overshoot, no drain). ACC's generic on/off toggle FIGHTS this (writes 100 = overshoot,
  # or off=5 = drains) and current_max=0 does not even gate Tensor's charge path, so on
  # these phones nothing worked. Here we DRIVE THE NATIVE PAIR from pause/resume_capacity
  # and skip the toggle entirely -- the 2023-era behavior that users confirm works.
  # Opt out (use the generic switch logic instead): touch $dataDir/.no-native-limit
  gcsl=; gcst=
  for _gd in ${NATIVE_DIRS:-/sys/devices/platform/google,charger /sys/devices/platform/soc/soc:google,charger}; do
    [ -f "$_gd/charge_stop_level" ] && [ -f "$_gd/charge_start_level" ] || continue
    gcsl=$_gd/charge_stop_level; gcst=$_gd/charge_start_level; break
  done
  nativeLimit=false
  { [ -n "$gcsl" ] && [ ! -f $dataDir/.no-native-limit ]; } && nativeLimit=true
  nativeMargin=false
  $nativeLimit && [ "$(getprop ro.soc.manufacturer 2>/dev/null)" != Google ] && nativeMargin=true


  # fix#305/#308: boot blacklist. If a charging node kernel-panicked / hard-rebooted
  # the device on a prior boot, journal_check (defined in probe-journal.sh, sourced via
  # misc-functions.sh) blacklists it here so it is never re-probed and cannot loop-panic
  # the device again. Guarded: a no-op if the probe is absent, and never fatal.
  command -v journal_check >/dev/null 2>&1 && { journal_check || :; } || :
  rm -f "$dataDir/.hold-switch-stock" "$dataDir/.hold-test-lease" "$dataDir/.hold-auto" "$dataDir/.hold-auto-on" "$dataDir/.hold-auto-budget" "$dataDir/.hold-auto-learned" "$dataDir/.hold-auto-pending" "$dataDir/.hold-auto-rejected" "$dataDir/.hold-recovery-hot" "$dataDir/.hold-recovery-deadline" "$dataDir/.vfloat-on" "$dataDir/.vfloat-off" "$dataDir/.vfloat-bad" "$dataDir/.vfloat-stock" "$dataDir/.vfloat-learned" "$dataDir/logs/vfloat.log" "$dataDir/logs/hold-auto-history.log" "$dataDir/logs/hold-auto-last.txt" "$dataDir/logs/float-guard-last.txt" "$dataDir/logs/float-guard-sample.txt" 2>/dev/null || :

  apply_on_boot
  [[ "${maxChargingVoltage[*]-}" != *::*::* ]] || touch $TMPDIR/.volt-custom 2>/dev/null || :

  # rc21 (field report, Redmi Note 10 Pro / sweet -- "battery is draining rather than charging",
  # reproduced on a Mi A3 on a wall charger): recover a charger input that a previous run left
  # starved.
  #
  # The trap: a small value on the input-current nodes starves the charger, the charger then
  # drops OFFLINE, and the only code that restores those nodes -- `[ -n "${maxChargingCurrent[0]-}" ]
  # || set_ch_curr -` in the charging branch -- runs only while the phone is seen as plugged in.
  # So the state that needs undoing is exactly the state that stops the undo from running. The
  # phone sits on a cable at usb/current_max=0 and discharges until someone physically replugs,
  # while ACC's own sweep re-enables a charger its leftover cap is starving. The reporter's
  # ledger shows this precisely: `usb/current_max <- 50000 (was 1800000)` and then an hour of
  # enable-revive sweeps.
  #
  # Init is the one place this can be undone safely: it runs on every daemon start and reboot,
  # before any limit is applied, and it is not gated on the online state that the starvation
  # itself destroys. Only ever RAISES a node back to the default ACC recorded for it, and only
  # when the user has configured no current limit at all -- so it can never weaken a cap the
  # user asked for, and it cannot overcharge (input current is not the charge switch).
  # The marker lives in tmpfs and is wiped on every boot, but the cap it stands for is persisted in
  # config. apply_on_plug refuses to apply a current cap while the marker is absent, so without this
  # the FIRST charge after every reboot ran with the guard active and skipped every node that
  # actually throttles: the cap was configured, displayed as active, and enforced nowhere. The
  # config is the durable record of intent; the marker is only its runtime shadow, so rebuild it.
  # Replace stale Tensor power_supply mirrors immediately on upgrade/restart. A live Pixel 6a
  # accepted those writes, reverted every node, and kept drawing 1.4 A. MSC_FCC is the charger's
  # durable min-election: ACC gets one DEBUGFS ballot and Android retains its independent thermal
  # ballot, so neither can weaken the other. Reducing an old expanded array to its requested mA
  # makes the normal set_ch_curr path rebuild and persist the synthetic entry on the next tick.
  if command -v msc_fcc_init >/dev/null 2>&1 && msc_fcc_init; then
    echo 'gvotable/MSC_FCC::v000::-1' > $TMPDIR/ch-curr-ctrl-files
    touch $TMPDIR/.mcc-read
    case "${maxChargingCurrent[1]-}" in
      gvotable/MSC_FCC::*) ;;
      *)
        if [ -n "${maxChargingCurrent[0]-}" ]; then
          _mcm=${maxChargingCurrent[0]}
          maxChargingCurrent=($_mcm)
          # Persist during init. Otherwise the first loop re-sources the old expanded mirror list
          # from disk before it can reach the ordinary expansion branch, undoing the migration.
          set_ch_curr "$_mcm" && . $execDir/write-config.sh own:mcc || :
          unset _mcm
        fi
        ;;
    esac
    if [ -z "${maxChargingCurrent[0]-}" ] \
      && [ -f "${dataDir:-/data/adb/vr25/acc-data}/.msc-fcc-debugfs-vote" ]; then
      msc_fcc_vote - || :
    fi
  fi

  [ -n "${maxChargingCurrent[0]-}" ] && { touch $TMPDIR/.mcc-custom 2>/dev/null || :; }

  if [ -z "${maxChargingCurrent[0]-}" ] && [ -f $TMPDIR/ch-curr-ctrl-files ]; then
    while IFS= read -r _ccl || [ -n "${_ccl:-}" ]; do
      case "$_ccl" in ''|'#'*) continue;; esac
      _ccf=${_ccl%%::*}                 # node path
      _ccd=${_ccl##*::}                 # the default ACC captured for it
      case "${_ccd:-x}" in ''|*[!0-9]*) continue;; esac
      case "$_ccf" in /*) : ;; *) _ccf=/sys/class/power_supply/$_ccf;; esac
      [ -w "$_ccf" ] || continue
      _ccn=$(cat "$_ccf" 2>/dev/null)
      case "${_ccn:-x}" in ''|*[!0-9]*) continue;; esac
      # only lift a node that is BELOW its recorded default; never lower one
      [ "$_ccn" -lt "$_ccd" ] 2>/dev/null || continue
      # ...and only one ACC could plausibly have ZEROED itself. "Below the recorded default" is
      # not the same as "a leftover ACC cap": during an HVDCP/QC ramp the charger driver holds
      # these nodes at real intermediate values on the way up, and they are legitimately below a
      # default captured in some earlier session. Lifting those fights the negotiation and it
      # collapses to the 5V DCP fallback -- field report on a curtana (Redmi Note 9S), where this
      # block overwrote usb/current_max 2450000->2600000, main/current_max 1600000->3000000,
      # main/input_current_settled 1850000->2600000 and pc_port/current_max 2150000->2600000 in
      # one pass, and the phone charged at 1.5A/5V afterwards with no fast charge. Upstream ACC
      # has no such restore, which is why it was unaffected.
      #
      # A cap ACC wrote for a cut reads 0, or a token value like 10000 on a current-cap switch.
      # Anything at or under 100mA is that; anything above is the driver mid-negotiation and is
      # none of our business. This keeps the bug the block exists for (ACC left a node at 0) and
      # drops the case where it was overwriting live values.
      [ "$_ccn" -le 100000 ] 2>/dev/null || continue
      # rc22: lift it HIGH, not back to the captured number. That number is only whatever the node
      # read when ACC first identified it, and if that happened on a weak source it is 500000 --
      # so "restoring" it caps the phone at 500mA on a 2A charger, over and over, every time the
      # driver zeroes the node. Device-proven on a Mi A3 on a HVDCP-3 charger: this block wrote
      # 500000 to input_current_settled, pc_port/current_max and usb/current_max within one second,
      # with the ledger reason "no current limit configured", and the phone sat at 5V/500mA.
      # The driver clamps a too-high value to what the charger can actually deliver, which is the
      # correct answer and the one the uninstaller already writes for these same nodes. Only INPUT
      # nodes get this; a battery-side charge current keeps its recorded default.
      case "$_ccf" in
        */current_max|*/input_current|*/input_current_limit|*/input_current_settled) _ccd=5000000;;
      esac
      echo "$_ccd" > "$_ccf" 2>/dev/null || :
      command -v _wlog >/dev/null 2>&1 \
        && _wlog "init restore $_ccf <- $_ccd (was $_ccn; no current limit configured)" || :
    done < $TMPDIR/ch-curr-ctrl-files
    unset _ccl _ccf _ccd _ccn
  fi

  # rc21 (same field report, and reproduced on a Mi A3 on a wall charger): release a charge
  # switch that a previous run left in its CUT position.
  #
  # This is the half that actually strands phones. A switch left cut -- `input_suspend=1` on the
  # A3 -- suspends the charger input, so the charger reads OFFLINE and every input-current node
  # reads 0. ACC's release paths all sit inside the charging branch, which only runs while it
  # believes it is plugged in, so the one thing that would undo the cut is disabled by the cut.
  # The phone then discharges on a live cable indefinitely and SURVIVES REBOOTS: verified here,
  # where a full reboot came back with input_suspend still 1, online 0, and the charger correctly
  # identified as USB_HVDCP_3 the whole time. Writing 0 to that single node restored 2.28 A
  # instantly.
  #
  # Only runs when ACC does not currently want a cut, i.e. the level is genuinely BELOW the
  # user's pause level, so it can never fight a legitimate pause and can never overcharge: at or
  # above the limit this does nothing at all. Percent limits only -- a mV pause_capacity is left
  # to the normal path. The writes are the same idempotent sweep used on the resume side: a node
  # already permissive is not re-poked, which matters because re-writing these re-triggers AICL
  # and collapses fast charge.
  # The level through the path batt-interface resolved, never a hardcoded "battery": Huawei/Honor
  # name it "Battery", the cat failed, and under set -e the assignment took the whole daemon down
  # on every start since rc21 (STK-L22: start, exit code 1, no flight log, charging unmanaged).
  case "${battCapacity:-battery/capacity}" in
    /*) _icf=$battCapacity;; *) _icf=/sys/class/power_supply/${battCapacity:-battery/capacity};;
  esac
  _icl=; { read -r _icl < "$_icf"; } 2>/dev/null || :
  _icp=${capacity[3]-}
  case "${_icl:-x}" in ''|*[!0-9]*) _icl=;; esac
  case "${_icp:-x}" in ''|*[!0-9]*) _icp=;; esac
  # rc22: ...and only when no THERMAL pause is in force. "Level below the pause level" says nothing
  # about temperature, so on a hot pack this swept every cut node permissive and undid a max_temp
  # pause the main loop then had to re-apply -- the field report's repeated re-enables above
  # max_temp, logged here as `init release ... (left cut, level N < pause M)`. See _temp_hold: it
  # blocks only on a positive over-temperature reading, so an unreadable sensor still releases and
  # the stranded-cut recovery this block exists for is preserved.
  if [ -n "$_icl" ] && [ -n "$_icp" ] && [ "$_icp" -le 100 ] 2>/dev/null \
     && [ "$_icl" -lt "$_icp" ] 2>/dev/null && ! _temp_hold; then
    ( cd /sys/class/power_supply 2>/dev/null || exit 0
      for _idi in */input_suspend */charge_disable */batt_slate_mode */op_disable_charge */disable_charging; do
        [ -w "$_idi" ] || continue
        [ "$(cat "$_idi" 2>/dev/null)" = 0 ] && continue
        command -v _wlog >/dev/null 2>&1 && _wlog "init release $_idi <- 0 (left cut, level $_icl < pause $_icp)" || :
        echo 0 > "$_idi" 2>/dev/null || :
      done
      for _ien in */charging_enabled */battery_charging_enabled */charge_enabled */charging_enable */enable_charging */enable_charger; do
        [ -w "$_ien" ] || continue
        [ "$(cat "$_ien" 2>/dev/null)" = 1 ] && continue
        command -v _wlog >/dev/null 2>&1 && _wlog "init release $_ien <- 1 (left cut, level $_icl < pause $_icp)" || :
        echo 1 > "$_ien" 2>/dev/null || :
      done ) || :
  fi
  unset _icl _icp

  touch $TMPDIR/.minCapMax
  # rc16: clear TRANSIENT auto-lock markers on (re)start so a crash mid-scan can never
  # lock the scanner out forever (the audit bug). The attempt-count, give-up flag and
  # blacklist are intentionally NOT cleared here so reruns stay bounded across the
  # scanner's own daemon restart; they reset when charging stops (see is_charging).
  rm $TMPDIR/.testingsw $TMPDIR/.sw-at $TMPDIR/.sw-strict-done $TMPDIR/.breach \
     $TMPDIR/.autolock-tried $TMPDIR/.lockfail-count \
     $TMPDIR/.statusheal $TMPDIR/.statusheal-gaveup \
     $TMPDIR/.resumewarned 2>/dev/null || :   # rc6 (H5)/rc8/rc15: clear self-heal + resume-warn markers on (re)start (NOT $dataDir/.user-locked or the $dataDir/.warn-* rate-limit stamps, which persist by design)
  # rc19 recovery: a killed manual scan (SIGKILL skips its restore trap) can leave a
  # charge-current node pinned at 0 -> the phone will not charge until reboot, because
  # enable_charging only restores the LOCKED switch, not other nodes. When plugged in,
  # restore candidate switches to their ON value ONCE at (re)start to un-pin it, so AccA's
  # "restart daemon" recovers charging with no reboot. Subshell isolates cycle_switches'
  # chargingSwitch writes from the locked config value (set_dp re-sources $config anyway).
  if $nativeLimit; then
    # rc2: record the native firmware limit as the (locked) switch so AccA shows it instead of an
    # empty "Automatic". The daemon drives it via sync_native_limit regardless of chargingSwitch,
    # but an empty switch reads as "nothing is holding" and users re-run Find-Switch in vain (and
    # the early-cap skips). Cosmetic + idempotent: fills an EMPTY switch only, never overrides a
    # user's choice; nativeLimit still owns the actual hold.
    _srccfg
    # rc21: do not refill with a node that is on the blocked list. _drop_blocked_sw clears the
    # switch precisely because it is blocked; this cosmetic refill then saw an empty switch and
    # put the same blocked node straight back, so on Tensor the drop never stuck (Pixel 9a: the
    # warning fired every restart while config.txt still named the blocked node).
    if [ -z "${chargingSwitch[*]-}" ] \
      && ! { command -v sw_blacklisted >/dev/null 2>&1 && sw_blacklisted "$gcsl"; }
    then
      # This refill is COSMETIC (see above): it exists so AccA shows the native limit instead of
      # an empty "Automatic". It is the daemon filling in its own choice, so it must not claim the
      # USER locked it. It used to write the " --" marker and touch .user-locked, which had two
      # real consequences beyond the label: misc-functions' lock arm treats .user-locked as
      # "RESPECT a manual lock, NEVER auto-replace", so a Tensor phone whose charge_stop_level
      # stopped holding would only warn instead of self-healing onto another switch; and
      # write-config's pbim arm skips its deliberate auto-mode switch reset for a marked switch.
      # A non-empty value alone satisfies the cosmetic goal, so write it bare.
      ( chargingSwitch=("$gcsl" 100 pcap)
        . "$execDir/write-config.sh" own:s
      ) || :
      _srccfg
    fi
    sync_native_limit 2>/dev/null || :   # set the firmware limit at once (no toggle/overshoot)
  else
    online 2>/dev/null && ( cycle_switches on ) >/dev/null 2>&1 || :
  fi
  _initSwitchConfig="${chargingSwitch[*]-}"
  ctrl_charging
  exit $?


else


  args="$(echo "$@" | sed -E 's/(--init|-i)//g')"


  # filter out missing and problematic charging switches (those with unrecognized values)

  filter_sw() {
    local over3=false
    [ $# -gt 3 ] && over3=true
    # rc(6.3.1): the MTK current_cmd idle switch is promoted above input_suspend, but it can
    # only be trusted where cycle_switches can read real current to verify it actually cuts.
    # On a device with NO current sensor (currFile is the dummy), verification is blind, so
    # drop current_cmd here and let input_suspend (which physically cuts the input) be chosen
    # instead -- never blind-lock a non-cutting idle switch. Real-sensor devices keep it.
    case "$1" in *mtk_battery_cmd/current_cmd*) [ "${currFile-}" != "${TMPDIR-}/.dummy-mcc" ] || return 1;; esac
    # rc(6.4): drop pure throttle / feature-toggle nodes that scan-OK-but-never-HOLD --
    # they reduce current or re-flag a mode, they do not stop charging, so locking one
    # only overcharges-then-recovers. cycle_switches' sustained current check would reject
    # them anyway; excluding up front avoids the lock window + test latency. NOTE: only the
    # unambiguous throttles are listed. Device-dependent stops (siop_level on Samsung,
    # night_charging on Xiaomi) are NOT excluded -- the sustained current check validates
    # those per device, so we never remove a switch that genuinely holds somewhere.
    #
    # rc21: *_now joins them. Under the power_supply ABI *_now is always an instantaneous
    # reading, not a setting, so the "on" value captured for one is just whatever current
    # happened to be flowing during the scan (a Redmi Note 9S got `usb/input_current_now
    # 602075 0`, and every sweep pinned that stale 0.6 A back over the live value). AMPS
    # already refuses these (_now$ in its deny list); this brings the candidates in line.
    #
    # rc21: and the test now runs against every name the entry EXPANDS to, not only the
    # entry itself. ctrl-files.sh ships globs (`*/*charging_enable* 1 0`), and a glob matches
    # none of these literals, so the check passed and the expansion below then emitted
    # battery/step_charging_enabled -- a node this list exists to keep out. The daemon
    # auto-locked it on a Mi A3 after a clean install, giving a "switch" that cannot hold.
    sw_excluded() {
      case "$1" in
        *charging_policy*|*step_charging*|*restricted_charging*|*cool_mode*|*cool_down*|*system_temp*level*|*temp_cool*|*hmt_ta_charge*) return 0;;
        *_now) return 0;;
      esac
      return 1
    }
    if sw_excluded "$1"; then return 1; fi
    for f in $(echo $1); do
      # An excluded expansion drops only itself, so a glob's good matches still register.
      # In an over-3 group the nodes are written together as one switch, so a bad member
      # voids the whole group, which is what the loop below already does on any failure.
      if sw_excluded "$f"; then
        if $over3; then return 1; fi
        continue
      fi
      # rc21: honour the crash blacklist here too. AMPS refuses to write a blacklisted node,
      # but the daemon kept its own separate list and never consulted AMPS's, so a node blocked
      # in the app was still picked and written by ACC: on a Mi A3 with input_suspend blocked,
      # AMPS logged 12 refusals while the daemon cut charging with that same node. Dropping it
      # as a CANDIDATE (rather than refusing the write later) means the daemon never locks it,
      # so there is no half-applied switch to unwind and enable_charging is never blocked from
      # restoring one. A node with no candidates left is surfaced by the existing breach
      # monitor, which is the honest outcome: the limit is not held, and it says so.
      if command -v sw_blacklisted >/dev/null 2>&1 && sw_blacklisted "$f"; then
        if $over3; then return 1; fi
        continue
      fi
      if [ -f "$f" ] && chmod a+r $f 2>/dev/null \
        && {
          ! cat $f > /dev/null 2>&1 \
          || [ -z "$(cat $f 2>/dev/null)" ] \
          || grep -Eiq '^([0-9]+|0 0|0 1|on|off|(en|dis)abl(e|ed))$' $f
        }
      then
        if command -v mtk_current_flag >/dev/null 2>&1 && mtk_current_flag "$f"; then
          $over3 && printf '%s 0 1 ' "$f" || printf '%s 0 1\n' "$f"
        else
          $over3 && printf "$f $2 $3 " || printf "$f $2 $3\n"
        fi
      else
        return 1
      fi
    done
  }


  # log
  #
  # rc22: LOGGING MUST NEVER COST THE LIMIT.
  #
  # Both of these were unsuppressed (inherited from VR-25, its accd line 563). If $dataDir/logs could
  # not be created or written - a full /data, a corrupted data partition, an SELinux denial, a
  # filesystem not fully mounted at the moment the daemon starts - then `exec >` failed and the daemon
  # ABORTED at startup. Charge control was therefore lost because a log file could not be opened, and
  # it was lost silently: the redirect that would have recorded the reason is the thing that failed.
  #
  # This cannot be hit through a normal install ($domain and $id are hardcoded, so $dataDir always
  # resolves to /data/adb/vr25/acc-data) which is why it has never been reported. It is still the wrong
  # priority. The limit is the product; the log is a convenience. Fall back to discarding output and
  # keep enforcing.
  #
  # $TMPDIR keeps its own mkdir because the daemon genuinely cannot run without it (the tmpfs is wiped
  # every boot, and a cold `accd --init` died at the lock with exit 13 before this existed). A failure
  # there still surfaces, at the lock, where it is diagnosable.
  mkdir -p $TMPDIR
  mkdir -p $dataDir/logs 2>/dev/null || :
  if true > $dataDir/logs/init.log 2>/dev/null; then
    exec > $dataDir/logs/init.log 2>&1
  else
    exec > /dev/null 2>&1
  fi
  set -x


  # prepare executables

  ln -fs $execDir/${id}.sh /dev/$id
  ln -fs $execDir/${id}.sh /dev/${id}d,
  ln -fs $execDir/${id}.sh /dev/${id}d.
  ln -fs $execDir/${id}a.sh /dev/${id}a
  ln -fs $execDir/service.sh /dev/${id}d

  mkdir -p $TMPDIR

  ln -fs $execDir/${id}.sh $TMPDIR/$id
  ln -fs $execDir/${id}.sh $TMPDIR/${id}d,
  ln -fs $execDir/${id}.sh $TMPDIR/${id}d.
  ln -fs $execDir/${id}a.sh $TMPDIR/${id}a
  ln -fs $execDir/service.sh $TMPDIR/${id}d

  if [ -d /sbin ]; then
    if grep -q '^tmpfs / ' /proc/mounts; then
      /system/bin/mount -o remount,rw / \
        || mount -o remount,rw /
    fi
    for h in $TMPDIR/$id \
      $TMPDIR/${id}d, $TMPDIR/${id}d. \
      $TMPDIR/${id}a $TMPDIR/${id}d
    do
      # `|| :`, not `|| break`. One name failing says nothing about the next -- a stale
      # non-symlink left by another tool blocks only itself -- and breaking abandoned every
      # remaining link over it. A Magisk phone here carries five /sbin acc entries; one
      # early failure used to leave as few as one.
      ln -fs $h /sbin/ 2>/dev/null || :
    done
  fi

  # ...and the same for a root provider whose own bin is already on PATH. /sbin only works where it
  # is a writable tmpfs overlay, which is Magisk; KernelSU and APatch have no /sbin at all, and
  # SuperSU has a read-only one with a non-tmpfs /, so the remount above is never even attempted
  # there and `su -c acc` is simply not found. The installer does this once at flash time; doing it
  # here too restores links an update removed, on the next daemon start rather than the next flash.
  #
  # Existence AND writability are checked first and every link is `|| :`, so a provider that lacks
  # the directory costs nothing. NOT VERIFIED ON SUPERSU -- there is no such device here. /su/bin
  # is the documented SuperSU location and the operation is inert when it is absent; the /dev/
  # prefix the installer prints stays the guaranteed answer there.
  for _pbin in /data/adb/ksu/bin /data/adb/ap/bin /su/bin /su/xbin; do
    [ -d "$_pbin" ] && [ -w "$_pbin" ] || continue
    ln -sf $execDir/${id}.sh   "$_pbin/$id"    2>/dev/null || :
    ln -sf $execDir/${id}a.sh  "$_pbin/${id}a" 2>/dev/null || :
    ln -sf $execDir/service.sh "$_pbin/${id}d" 2>/dev/null || :
  done
  unset _pbin


  # fix Termux's PATH (missing /sbin/)
  termuxSu=/data/data/com.termux/files/usr/bin/su
  grep -q 'PATH=.*/sbin/su' $termuxSu 2>/dev/null && {
    sed '\|PATH=|s|/sbin/su|/sbin|' $termuxSu > ${termuxSu}.tmp
    cat ${termuxSu}.tmp > $termuxSu # preserves attributes
    rm ${termuxSu}.tmp
  }


  # whitelist MTK-specific switch, if necessary
  if test -f /proc/mtk_battery_cmd/current_cmd \
    && ! test -f /proc/mtk_battery_cmd/en_power_path \
    && grep -q "^#/proc/mtk" $execDir/ctrl-files.sh
  then
    sed -i '/^#\/proc\/mtk/s/#//' $execDir/ctrl-files.sh
  fi


  cd /sys/class/power_supply/
  true > $TMPDIR/ch-switches_
  true > $TMPDIR/ch-switches__

  for f in $TMPDIR/plugins/ctrl-files.sh \
    ${execDir}-data/plugins/ctrl-files.sh \
    $execDir/ctrl-files.sh
  do
    [ -f $f ] && . $f && break
  done

  ls_ch_switches | grep -Ev '^#|^$|num_system_temp' | \
    while IFS= read -r chargingSwitch; do
      set -f
      set -- $chargingSwitch
      set +f
      [ $# -lt 3 ] && continue
      if [ $# -gt 3 ]; then
        while [ $# -ge 3 ]; do
          if ! filter_sw "$@" >> $TMPDIR/ch-switches__; then
            rm $TMPDIR/ch-switches__
            break
          fi
          [ $# -lt 3 ] || shift 3
        done
        [ -f $TMPDIR/ch-switches__ ] \
          && cat $TMPDIR/ch-switches__ >> $TMPDIR/ch-switches_ \
          && rm $TMPDIR/ch-switches__
      else
        filter_sw "$@" >> $TMPDIR/ch-switches_
      fi
      echo >> $TMPDIR/ch-switches_
    done

  ls_ch_switches | grep num_system_temp | \
    while IFS= read -r chargingSwitch; do
      chsw=($chargingSwitch)
      [ -f ${chsw[0]} ] || continue
      chsw[2]=$(cat ${chsw[2]})
      [ -n "${chsw[2]}" ] || continue
      echo "${chsw[*]}" >> $TMPDIR/ch-switches_
      for i in 1 2; do
        echo "${chsw[0]} ${chsw[1]} $((chsw[2] - i))" >> $TMPDIR/ch-switches_
      done
    done

  cat $dataDir/logs/parsed.log 2>/dev/null >> $TMPDIR/ch-switches_
  sed -i -e 's/ $//' -e '/^$/d' $TMPDIR/ch-switches_


  # read charging voltage control files
  #
  # NEVER RE-RECORD DEFAULTS WHILE A CAP IS APPLIED. Each entry is node::marker::DEFAULT, and the
  # default is simply whatever the node reads at this moment. Run this while a voltage cap is in
  # force and the CAP is recorded as the default -- after which "restore to default" writes the cap
  # back, forever, and no clear can ever release it.
  #
  # Measured on a Mi A3 after a run that set 4150mV and restarted the daemon:
  #     battery/voltage_max::v000::4150000     <- the cap, recorded as the default
  #     bms/voltage_max::v000::4400000         <- the one node discovered before the cap
  #     main/voltage_max::v000::4150000
  # Two of three poisoned, and the pack then floated at 4.15V on a 4.4V cell with a config and a UI
  # that both read "no limit". The same mechanism is what left that phone at a 3.9V float earlier:
  # the default had been snapshotted at 3900000.
  #
  # This is the voltage twin of a hazard the current path already documents -- a default snapshotted
  # on a laptop port is 500000, and replaying it later holds the phone at 500mA for the session.
  # There the snapshot is merely unhelpful; here it is self-perpetuating, because the value being
  # recorded is the very one the user asked to remove.
  #
  # So: if a cap is configured, keep whatever snapshot we already have and re-record nothing.
  # From the CONFIG FILE, not the array: this runs at init before the config is sourced, so an array
  # test is always empty here and never fires. Measured -- the guard was present and the snapshot was
  # poisoned regardless.
  # The CANONICAL config path, not $config. By this point $config can be the daemon's own
  # stripped tmpfs copy from a previous exit, which predates the cap the user just set -- so
  # the guard read an empty value and stood down exactly when it was needed.
  _vcapline=$(sed -n 's/^maxChargingVoltage=(//p' ${config:-} 2>/dev/null | sed -n '1p')
  # $config can be the daemon's own stripped tmpfs copy from a previous exit, which predates the
  # cap the user just set -- so fall through to the canonical file rather than read an empty
  # value and stand down exactly when the guard is needed. Trying $config first keeps this
  # drivable from a fixture.
  [ -n "${_vcapline:-}" ] || _vcapline=$(sed -n 's/^maxChargingVoltage=(//p' /data/adb/vr25/acc-data/config.txt 2>/dev/null | sed -n '1p')
  _vcapline=${_vcapline%)}
  _vcapcfg=${_vcapline%% *}
  # Cold boot wipes tmpfs. Rebuild known originals from the persisted capped entries instead of
  # reading the capped nodes back as their own defaults.
  if [ -n "${_vcapcfg:-}" ] && [ ! -s $TMPDIR/ch-volt-ctrl-files ]; then
    true > $TMPDIR/ch-volt-ctrl-files.config
    for _vce in $_vcapline; do
      case "$_vce" in *::*::*) ;; *) continue;; esac
      _vcf=${_vce%%::*}; _vcd=${_vce##*::}
      case "$_vcf" in */*) ;; *) continue;; esac
      case "$_vcd" in ''|*[!0-9]*) continue;; esac
      printf '%s::v%s::%s\n' "$_vcf" "${_vcd#????}" "$_vcd" >> $TMPDIR/ch-volt-ctrl-files.config
    done
    grep -q / $TMPDIR/ch-volt-ctrl-files.config 2>/dev/null \
      && mv -f $TMPDIR/ch-volt-ctrl-files.config $TMPDIR/ch-volt-ctrl-files \
      || rm -f $TMPDIR/ch-volt-ctrl-files.config 2>/dev/null || :
    unset _vce _vcf _vcd
  fi
  if [ -n "${_vcapcfg:-}" ] && [ -f $TMPDIR/ch-volt-ctrl-files ]; then
    _wlog "volt ctrl-files: keeping the existing defaults, a ${_vcapcfg}mV cap is applied" 2>/dev/null || :
  else
  rm $TMPDIR/.mcc-read 2>/dev/null
  [ ! -f $TMPDIR/ch-volt-ctrl-files ] || cp -f $TMPDIR/ch-volt-ctrl-files $TMPDIR/ch-volt-ctrl-files.prev 2>/dev/null || :
  true > $TMPDIR/ch-volt-ctrl-files_
  ls -1 $(ls_volt_ctrl_files | grep -Ev '^#|^$') 2>/dev/null | \
    while read file; do
      chmod a+r $file 2>/dev/null && grep -Eq '^4[1-4][0-9]{2}' $file || continue
      grep -q '.... ....' $file && continue
      echo ${file}::$(sed -n 's/^..../v/p' $file)::$(cat $file) \
        >> $TMPDIR/ch-volt-ctrl-files_
    done
  # Qualcomm's power_supply voltage_max nodes are firmware-owned mirrors: writes verify and then
  # snap back to 4.4V within seconds. The FV votable is the durable control. It is a paired
  # transaction: set force_val first, then enable force_active; restoring writes both saved values.
  # Prefer it exclusively when present so accd does not churn the transient mirror nodes forever.
  _fvb=/sys/kernel/debug/pmic-votable/FV
  # .fv-nohold is set by set-ch-volt when an FV vote was accepted by the node but never held.
  # Without this the next discovery would pick FV again, fail again, and drop the power_supply
  # mirrors again - leaving a phone whose votable does not actually control voltage with no cap
  # at all. tmpfs, so a reboot gives the votable one more chance.
  if [ -f $_fvb/force_val ] && [ -f $_fvb/force_active ] && [ ! -f $TMPDIR/.fv-nohold ]; then
    _fvv=$(cat $_fvb/force_val 2>/dev/null); _fva=$(cat $_fvb/force_active 2>/dev/null)
    case "${_fvv:-x}:${_fva:-x}" in
      *[!0-9:]*) : ;;
      *)
        true > $TMPDIR/ch-volt-ctrl-files_
        # THE THIRD FIELD IS THE RESTORE TARGET, so it must never be read out of a votable that is
        # currently forcing something. Found live on a Mi A3: discovery ran while a 4150mV cap was
        # applied and recorded force_val::v000::4150000 and force_active::1::1 as the DEFAULTS, so
        # every later release re-applied the cap. The phone sat at a 4.15V float at 34% with the
        # config reading () and nothing on screen explaining it -- a stranded cap that healed only
        # on reboot, and re-poisoned itself on the next discovery.
        #
        # force_active=1 means 'a force is in effect'; it is never a resting state, so 0 is always
        # its correct restore target. force_val keeps its live value only when nothing is being
        # forced, which preserves a genuine vendor default without ever latching a cap.
        _fvdef=0
        [ "${_fva:-0}" = 0 ] && _fvdef=$_fvv || :
        printf '%s::v000::%s\n' "$_fvb/force_val" "${_fvdef:-0}" >> $TMPDIR/ch-volt-ctrl-files_
        printf '%s::1::0\n' "$_fvb/force_active" >> $TMPDIR/ch-volt-ctrl-files_
        # RELEASE WHAT WE ARE ABOUT TO STOP TRACKING.
        #
        # Going FV-exclusive drops the power_supply voltage_max mirrors out of the list, and the
        # list IS the release path: `acc -s maxChargingVoltage=` walks it, so a cap already applied
        # to a mirror becomes unreachable. It then sits on the hardware with the config reading (),
        # which is the state that leaves a pack refusing to charge -- the Mi A3 found flat with
        # voltage_max pinned is exactly this. Measured here: battery/voltage_max and
        # main/voltage_max both held 4150000 against an empty config, and they did NOT snap back;
        # a restore to 4400000 stuck just as firmly. The mirrors are durable on this hardware, so
        # handing voltage to the votable without releasing them first strands the cap.
        #
        # .prev carries the highest default ever recorded per node (the monotonic rule below), so
        # it is the only trustworthy restore value: the freshly-read one may BE the cap.
        if [ -f $TMPDIR/ch-volt-ctrl-files.prev ]; then
          while IFS= read -r _fvl; do
            case "$_fvl" in ''|'#'*|*pmic-votable/FV/*) continue;; esac
            _fvn=${_fvl%%::*}; _fvd=${_fvl##*::}
            case "${_fvd:-x}" in ''|*[!0-9]*) continue;; esac
            case "$_fvn" in /*) :;; *) _fvn=${PS:-/sys/class/power_supply}/$_fvn;; esac
            [ -f "$_fvn" ] || continue
            [ "$(cat "$_fvn" 2>/dev/null)" = "$_fvd" ] && continue
            chmod 0644 "$_fvn" 2>/dev/null || :
            echo "$_fvd" > "$_fvn" 2>/dev/null || :
            command -v _wlog >/dev/null 2>&1 \
              && _wlog "volt mirror released $_fvn <- $_fvd (FV votable now owns voltage)" || :
          done < $TMPDIR/ch-volt-ctrl-files.prev
          unset _fvl _fvn _fvd
        fi
      ;;
    esac
  fi
  unset _fvb _fvv _fva _fvdef
  grep -q / $TMPDIR/ch-volt-ctrl-files_ || rm $TMPDIR/ch-volt-ctrl-files_
  # Same monotonic rule as the current side: a recorded default may never go DOWN. The window this
  # closes is the moment just after a clear, when the config already reads () but the nodes still
  # hold the cap -- discovery then records the cap as the ceiling and no release can ever undo it.
  if [ -f $TMPDIR/ch-volt-ctrl-files.prev ] && [ -s $TMPDIR/ch-volt-ctrl-files_ ]; then
    awk -F'::' '
      NR==FNR { if ($1 != "") { if (!($1 in d) || $3+0 > d[$1]+0) d[$1]=$3 } ; next }
      { if ($1 in d && d[$1]+0 > $3+0) print $1"::"$2"::"d[$1]; else print $0 }
    ' $TMPDIR/ch-volt-ctrl-files.prev $TMPDIR/ch-volt-ctrl-files_ > $TMPDIR/ch-volt-ctrl-files.m 2>/dev/null       && [ -s $TMPDIR/ch-volt-ctrl-files.m ] && mv -f $TMPDIR/ch-volt-ctrl-files.m $TMPDIR/ch-volt-ctrl-files_ 2>/dev/null || :
  fi
  rm -f $TMPDIR/ch-volt-ctrl-files.prev $TMPDIR/ch-volt-ctrl-files.m 2>/dev/null || :
  fi


  # exclude troublesome ctrl files
  for file in $TMPDIR/ch-*_; do
    awk '!seen[$0]++' $file | grep -Eiv 'parallel|::-|bq[0-9].*/current_max' > ${file%_}
    rm $file
  done
  # Unlike a missing ch-volt-ctrl-files file, this marker unambiguously means voltage discovery is
  # finished. CLI sets arriving before it retain bare intent; sets after it can honestly report
  # unsupported hardware. Publish it only after the final filtered file has been moved into place.
  touch $TMPDIR/.mcv-read


  # prepare default config help text and version code for oem-custom.sh and write-config.sh
  sed -n '/^# /,$p' $execDir/default-config.txt > $TMPDIR/.config-help
  sed -n '/^configVerCode=/s/.*=//p' $execDir/default-config.txt > $TMPDIR/.config-ver


  # preprocess battery interface
  . $execDir/batt-interface.sh


  # start $id daemon
  rm $TMPDIR/.ghost-charging 2>/dev/null
  if [ -f $TMPDIR/.install-notes ]; then
    $TMPDIR/acca $config --notif "$(cat $TMPDIR/.install-notes)"
    mv -f $TMPDIR/.install-notes $TMPDIR/.updated
  fi 2>/dev/null
  exec $0 $args
fi

exit 0
