# Config guards shared by every front-end and by the daemon.
#
# These three rules were each implemented in one place and missing from another, and in every case
# the path that missed them is the one AccA actually drives:
#
#   cfg_parses    accd's _srccfg and oem-custom.sh judged a config by SOURCING it and reading the
#                 exit status. srccfg_try had already been fixed to parse instead, for reasons
#                 measured on a Mi A3 and a Pixel 6a; the daemon kept the old form, where a false
#                 negative DELETES .config-good or overwrites the user's config with the defaults.
#   cfg_srcsafe   mksh does not honour `|| :` for a failure inside a dot-sourced file, so under
#                 set -e an ordinary config ending in a failing rule killed the caller outright.
#   cfg_check_kv  set-prop.sh refuses an out-of-range capacity and an array key. acca.sh's -s
#                 branch has its own assignment loop that reaches write-config.sh directly, so a
#                 value AccA sends was clamped by write-config and reported back as a success.
#
# Kept in its own file, not in misc-functions.sh, because acca.sh is the minimal front-end -- it is
# what AccA and the daemon call, many times a minute -- and must not parse 1700 lines to get three
# functions.

# Does this file PARSE? Parse-only; the file is never executed.
#
# The interpreter MUST be an absolute path: acc.sh runs with a PATH that does not always resolve a
# bare `sh` (early-cap.log records "sh: sh: No such file or directory"), and a bare `sh -n` that
# fails to EXEC is indistinguishable from a parse error, which would condemn every config. With no
# interpreter at all, say yes: wrongly rejecting a good config is worse than not catching a bad
# one, and every caller already tolerates a failed source.
cfg_parses() {
  [ -f "$1" ] || return 1
  for _cfpsh in /system/bin/sh /system/xbin/sh /bin/sh; do
    [ -x "$_cfpsh" ] || continue
    "$_cfpsh" -n "$1" 2>/dev/null || return 1
    return 0
  done
  return 0
}

# Source a file without letting its exit status abort the caller. Restores errexit exactly as it
# was, so a caller that never enabled it is left unchanged.
cfg_srcsafe() {
  case $- in
    *e*) set +e; . "$1" 2>/dev/null; set -e;;
    *) . "$1" 2>/dev/null || :;;
  esac
}

# Call inside a subshell: fd 0 holds the lock until that transaction exits.
# Android mksh closes higher descriptors when it executes flock; fd 0 is inherited.
cfg_lock() {
  local _cfl=
  _cfl=$(readlink -f "$1") && [ -n "$_cfl" ] || return 1
  # flock is a toybox applet, and it is not on every ROM ACC runs on. Refusing every write there
  # would take away the ability to change a setting at all, which is far worse than the narrow
  # race the lock closes. Degrade to the pre-lock behaviour: the read-merge-publish below still
  # rebases on what is on disk, so a lost update needs two writers inside the same few
  # milliseconds rather than the same few minutes.
  if ! command -v flock >/dev/null 2>&1; then
    command -v warn_once_per >/dev/null 2>&1       && warn_once_per noflock 86400 "ACC: this ROM has no flock, so config writes cannot be serialised. Settings still save; two apps writing at the same instant could still lose one change." || :
    return 0
  fi
  exec 0>>"$_cfl.lock" || return 1
  if command -v timeout >/dev/null 2>&1; then
    timeout 10 flock -x 0 && return 0
  else
    flock -xn 0 && return 0
  fi
  echo "Config is busy or locking is unavailable; no settings were saved." >&2
  return 1
}

# Parse-and-validate one key=value before it can reach write-config.sh. Returns 2 and explains on
# stderr when the value must not be written; 0 when it may.
#
# write-config clamps anything outside the documented ranges to 80 and drops a non-numeric value
# entirely, so without this the number on screen is not the number in force and nothing says so.
# Measured on a Mi A3 running rc22, with the front-end reporting success every time:
#
#     acc -s pause_capacity=999  ->  exit 0, prints the tick, stores 80
#     acc -s pause_capacity=101  ->  exit 0, prints the tick, stores 80
#     acc -s pause_capacity=abc  ->  exit 0, prints the tick, stores 75
#
# A non-numeric pause capacity also moved shutdown_capacity to 0, so garbage in one field disabled
# protection in another.
# This is the more important of the two front-end paths: `-s key=value` is what AccA sends for
# every setting the app writes, and what the daemon uses internally. write-config's own clamp
# stays exactly as it is -- it is the backstop for a corrupt config FILE, not for a user command.
#
# Ranges are the documented ones and match acc.sh exactly: percent, or millivolts. An EMPTY value
# is allowed through untouched: clearing a key is a legitimate operation and the daemon relies on
# it.
cfg_check_kv() {
  case "$1" in
    # ARRAYS in the config. Assigning one as a scalar leaves write-config reading ${capacity[0]} as
    # the whole string and every other field falling back to its default, so the command reports
    # success and changes nothing. charging_switch is NOT listed: it is a scalar setter, and the
    # daemon itself uses it.
    capacity=*|temperature=*|cooldownRatio=*|cooldown_ratio=*|loopDelay=*|loop_delay=*)
      echo "Cannot set ${1%%=*} directly: it is an array in the config." >&2
      echo "Use the individual settings, for example:" >&2
      echo "  acc -s shutdown_capacity=5 cooldown_capacity=60 resume_capacity=70 pause_capacity=75 capacity_mask=false" >&2
      echo "  acc -s cooldown_temp=45 max_temp=50 resume_temp=40 shutdown_temp=55" >&2
      echo "  acc 75 70    (shortcut for pause and resume capacity)" >&2
      return 2
    ;;
    # REFUSE an out-of-range capacity, the way the shorthand `acc 999` already does. rc21 added
    # that check to the shorthand only, so the -s form stayed the "success tick over a value you
    # did not ask for" that the shorthand fix exists to stop.
    #
    # cooldown_capacity is deliberately absent: it uses 101 to mean "disabled", a different domain
    # that this rule would wrongly reject.
    pause_capacity=*|resume_capacity=*|shutdown_capacity=*|pc=*|rc=*|sc=*)
      _cgv=${1#*=}
      [ -n "${_cgv:-}" ] || return 0
      case "$_cgv" in
        *[!0-9]*)
          echo "Invalid ${1%%=*}: $_cgv" >&2
          echo "Expected a number: 0-100 (percent) or 3001-5000 (mV)" >&2
          return 2
        ;;
      esac
      if [ "$_cgv" -le 100 ] 2>/dev/null; then return 0; fi
      if [ "$_cgv" -ge 3001 ] 2>/dev/null && [ "$_cgv" -le 5000 ] 2>/dev/null; then return 0; fi
      echo "Capacity out of range: $_cgv" >&2
      echo "Expected 0-100 (percent) or 3001-5000 (mV)" >&2
      return 2
    ;;
    # THE CHARGE LIMITS, every spelling, on both front-ends.
    #
    # `acc -s maxChargingVoltage=abc` answered with the success tick and set nothing. Two separate
    # holes produced that one wrong answer, which is why the check belongs here and not in either
    # of them:
    #
    #   1. set-ch-volt.sh's branches are arithmetic comparisons. A non-number is false in all three,
    #      so execution fell past the whole chain to the `touch` after it and returned 0.
    #   2. set-prop.sh's apply path keys on `mcv` and `max_charging_voltage` only. The CONFIG
    #      spelling `maxChargingVoltage` is accepted by its clear path but not its apply path, so
    #      that form never reached the setter at all -- it wrote the config bare and left the daemon
    #      to make sense of it. Device-verified on a Mi A3: exit 0 and a ✅ for `abc`.
    #
    # cfg_check_kv is the one gate both `acc -s` (set-prop.sh) and `acca -s` (acca.sh) already run
    # every key through, so one case here covers every spelling and both front-ends, instead of a
    # second copy of the rule in each setter free to drift the way the mcc and mcv gates did.
    #
    # Deliberately permissive about FORM, strict about nonsense: the accepted values are a bare
    # number, empty or "-" to clear, a node spec (path::min::max), and for current a percentage.
    # So the rule is "must contain a digit unless it is a clear", which is the same test set-prop.sh
    # already applies on its own `-v` and `-c` shorthands.
    max_temp=*|mt=*|shutdown_temp=*|st=*)
      _cgv=${1#*=}
      [ -n "${_cgv:-}" ] || return 0
      case "${1%%=*}" in max_temp|mt) _cgl=20 _cgh=60;; *) _cgl=40 _cgh=70;; esac
      case "$_cgv" in *[!0-9]*) ;; *) [ "$_cgv" -ge "$_cgl" ] && [ "$_cgv" -le "$_cgh" ] && return 0;; esac
      echo "Invalid ${1%%=*}: $_cgv" >&2
      echo "Expected a whole number from $_cgl to $_cgh (degrees Celsius)" >&2
      return 2
    ;;
    cooldown_temp=*|ct=*|resume_temp=*|rt=*)
      case "${1#*=}" in *[!0-9]*) echo "Invalid ${1%%=*}: ${1#*=}" >&2; echo "Expected a whole number (degrees Celsius)" >&2; return 2;; esac
      return 0
    ;;
    temp_level=*|tl=*|tempLevel=*)
      _cgv=${1#*=}
      [ -n "${_cgv:-}" ] || return 0
      case "$_cgv" in *[!0-9]*) ;; *) [ "$_cgv" -le 100 ] && return 0;; esac
      echo "Invalid ${1%%=*}: $_cgv" >&2
      echo "Expected a whole number from 0 to 100" >&2
      return 2
    ;;
    allow_idle_above_pcap=*|aiapc=*|batt_status_workaround=*|bsw=*|capacity_mask=*|cm=*|\
    current_workaround=*|cw=*|force_off=*|fo=*|off_mid=*|om=*|reboot_resume=*|rr=*|\
    reset_batt_stats_on_pause=*|rbsp=*|reset_batt_stats_on_plug=*|rbspl=*|reset_batt_stats_on_unplug=*|rbsu=*)
      case "${1#*=}" in true|false|'') return 0;; esac
      echo "Invalid ${1%%=*}: ${1#*=}" >&2
      echo "Expected true or false" >&2
      return 2
    ;;
    cooldown_capacity=*|cc=*|cooldown_charge=*|cch=*|cooldown_pause=*|cp=*)
      case "${1#*=}" in *[!0-9]*) echo "Invalid ${1%%=*}: ${1#*=}" >&2; echo "Expected a whole number" >&2; return 2;; esac
      return 0
    ;;
    cooldown_current=*|cdc=*)
      _cgv=${1#*=}
      case "${_cgv%\%}" in *[!0-9]*) echo "Invalid ${1%%=*}: $_cgv" >&2; echo "Expected mA or a percent" >&2; return 2;; esac
      return 0
    ;;
    prioritize_batt_idle_mode=*|pbim=*)
      case "${1#*=}" in true|false|no|'') return 0;; esac
      echo "Invalid ${1%%=*}: ${1#*=}" >&2
      echo "Expected true, false or no" >&2
      return 2
    ;;
    idle_apps=*|ia=*)
      case "${1#*=}" in *[!A-Za-z0-9_.,\ -]*) echo "Invalid ${1%%=*}: ${1#*=}" >&2; echo "Expected app IDs separated by commas or spaces" >&2; return 2;; esac
      return 0
    ;;
    ui_refresh=*|ur=*)
      case "${1#*=}" in *[!0-9]*) echo "Invalid ${1%%=*}: ${1#*=}" >&2; echo "Expected seconds (0, or 5 and up)" >&2; return 2;; esac
      return 0
    ;;
    warnings=*)
      case "${1#*=}" in on|off|true|false|1|0|'') return 0;; esac
      echo "Invalid warnings: ${1#*=}" >&2
      echo "Expected on or off" >&2
      return 2
    ;;
    language=*|lang=*|l=*)
      case "${1#*=}" in *[!A-Za-z-]*) echo "Invalid ${1%%=*}: ${1#*=}" >&2; echo "Expected a language code such as en or zh-rCN" >&2; return 2;; esac
      return 0
    ;;
    maxChargingVoltage=*|max_charging_voltage=*|mcv=*|\
    maxChargingCurrent=*|max_charging_current=*|mcc=*)
      _cgv=${1#*=}
      case "${_cgv:-}" in
        ''|-) return 0 ;;
        *[0-9]*) return 0 ;;
      esac
      echo "Invalid ${1%%=*}: $_cgv" >&2
      echo "Expected a number, a node spec (path::min::max), or '-' to clear." >&2
      return 2
    ;;
  esac
  return 0
}
