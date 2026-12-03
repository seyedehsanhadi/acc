print_ss_() {
  local IFS=$' \t\n'
  local csw="charging_switch=\"${chargingSwitch[*]-}\""
  case "$csw" in
    *\ --*) echo "$csw";;
    *) printf "%s" "$csw"; echo " ($(print_auto))";;
  esac
  echo
}


set_prop() {

  local restartDaemon=false
  local initDaemon=false
  local setRc=0
  local line=
  local two=
  local _cfgKeys=
  local _spArgs
  _spArgs=()

  case ${1-} in

    # set multiple properties
    *=*)
      . $defaultConfig
      # rc21: parse-safe, same reason as acc.sh. The defaults are already loaded above, so a
      # malformed config leaves those in memory. The writer refuses to replace an unreadable
      # existing file; defaults are used for a missing file.
      #
      # MUST stay guarded. set-prop.sh is shared by two front-ends: acc.sh, which sources
      # misc-functions.sh (where srccfg_try lives), and acca.sh, the minimal front-end used by
      # AccA and by the daemon itself, which sources neither. Calling srccfg_try unguarded here
      # made `$TMPDIR/acca $config --set charging_switch=` fail silently under acca.sh, so the
      # daemon could no longer clear a blocked charging switch -- device-proven on a Mi A3.
      if command -v srccfg_try >/dev/null 2>&1; then
        srccfg_try "$config" || :
      else
        . $config 2>/dev/null || :
      fi

      # rc21: these keys are ARRAYS in the config. Exporting one as a scalar (which is exactly
      # what `acc -s capacity="5 101 70 75 true"` does) leaves write-config reading ${capacity[0]}
      # as the whole string and ${capacity[4]} as empty, so every field silently falls back to its
      # default and the command reports success while changing nothing. The config header
      # documents the array shape, so users type this. charging_switch is NOT listed: it is a
      # scalar setter and the daemon itself uses it.
      # One rule, one place: cfg-guard.sh. acca.sh's -s branch needs the identical check and had
      # its own loop, so the two drifted -- the guard below refused `acc -s pause_capacity=999`
      # while `acca -s pause_capacity=999` wrote a clamped 80 and reported success.
      for _spk in "$@"; do
        if command -v cfg_check_kv >/dev/null 2>&1; then
          cfg_check_kv "$_spk" || return $?
        fi
        # All accepted spellings must reach the hardware setter, including config-style keys.
        case $_spk in
          maxChargingCurrent=*|max_charging_current=*) _spk=mcc=${_spk#*=};;
          maxChargingVoltage=*|max_charging_voltage=*) _spk=mcv=${_spk#*=};;
          tempLevel=*|temp_level=*) _spk=tl=${_spk#*=};;
        esac
        _spArgs[${#_spArgs[*]}]=$_spk
      done
      set -- "${_spArgs[@]}"

      # mksh ARRAY SEMANTICS. `name=value` assigns to name[0] and leaves name[1..n] alone, so
      # `export maxChargingCurrent=` clears the user's value and keeps every derived node entry:
      #
      #   maxChargingCurrent=(500 usb/current_max::500000::2200000 ...)
      #   export maxChargingCurrent=
      #   -> count is still 3, [0] is empty, and write-config publishes
      #      maxChargingCurrent=( usb/current_max::500000::2200000 ...)
      #
      # apply_on_plug iterates ${maxChargingCurrent[@]}, not [0], so those survivors are re-applied
      # on every loop and the cap can never be cleared. Measured on both test phones: after
      # `acc -s maxChargingCurrent=`, usb/current_max and main-charger/current_max stayed pinned at
      # 500000 with a config and a UI that both reported no limit, recoverable only by editing the
      # config and restarting the daemon. The same mechanism strands maxChargingVoltage: a 4000mV
      # cap cleared this way left a Mi A3 floating at 3.9V on a pack that charges to 4.4V.
      #
      # A cleared array key must be cleared WHOLE. Only the two derived-entry keys need this -- they
      # are the only ones where [1..n] are generated rather than typed by the user.
      export "$@"
      for _spk in "$@"; do _cfgKeys=${_cfgKeys:+$_cfgKeys,}${_spk%%=*}; done

      for _spa in "$@"; do
        case "$_spa" in
          maxChargingCurrent=|max_charging_current=|mcc=) maxChargingCurrent=() ;;
          maxChargingVoltage=|max_charging_voltage=|mcv=) maxChargingVoltage=() ;;
        esac
      done
      unset _spa

      # set_ch_curr REFUSES an out-of-range milliamp value (prints "[0-9999] mA only", returns
      # 11) - it never clamps. `|| :` swallowed that and left the refused scalar exported, so
      # write-config.sh's own clamp (`[ $mcc -le 9999 ] || mcc=9999`) then PERSISTED it: the
      # command told the user the value was refused and still wrote a 9999 mA cap nobody asked
      # for. Drop the key on a refusal so write-config falls back to ${maxChargingCurrent[@]}
      # and the stored value is left exactly as it was. Only exit 11 (the range refusal) is
      # treated this way; the documented no-control-file exit (0) still persists the intent for
      # the daemon to re-apply, and a failed apply (1) is unchanged.
      [ .${mcc-${max_charging_current-x}} = .x ] \
        || { echo $$ > $TMPDIR/.mcc-settling 2>/dev/null; set_ch_curr ${mcc:-${max_charging_current:--}}; } \
        || { setRc=$?; [ "$setRc" -ne 11 ] || unset mcc max_charging_current; }

      [ ".${mcv-${max_charging_voltage-x}}" = .x ] || {
        echo $$ > $TMPDIR/.mcv-settling 2>/dev/null
        set_ch_volt "${mcv:-${max_charging_voltage:--}}" || { setRc=$?; case "${mcv:-${max_charging_voltage:-}}" in -|*::*) ;; *[!0-9]*) unset mcv max_charging_voltage;; esac; }
        # A missing voltage cache is not self-healing on a warm restart: accd skips its init block
        # while .batt-interface.sh is valid. Force exactly one init when the setter queued bare
        # intent, or invalidated a failed candidate list, so discovery and the apply actually run.
        grep -q / $TMPDIR/ch-volt-ctrl-files 2>/dev/null \
          || [ -f $TMPDIR/.mcv-read ] || initDaemon=true
        # A resolved set/clear is serialized by .mcv-settling and needs no daemon restart. Stopping
        # here made the exit trap restore the old voltage while the CLI was applying the new one.
        # Only a genuinely missing/invalid cache needs a clean discovery init.
        ! $initDaemon || { ! daemon_ctrl stop >/dev/null || restartDaemon=true; }
      }

      [ -z "${tl-}${temp_level-}" ] || set_temp_level ${tl:-$temp_level}
      # The tick used to print HERE, before write-config.sh had published anything, so a set whose
      # config never reached disk still answered with a success mark. Defer it until after the
      # publish below, which is the first point at which the change is real.
      _spTick=true
    ;;

    # reset config
    r|--reset)
      ! daemon_ctrl stop > /dev/null || restartDaemon=true
      _resetRc=0
      ( cfg_lock "$config" || exit 1
        _reset=$config.reset.$$.tmp
        cat "$defaultConfig" > "$_reset" && mv -f "$_reset" "$config" \
          || { rm -f "$_reset"; exit 1; }
      ) || _resetRc=$?
      if [ "$_resetRc" != 0 ]; then
        ! $restartDaemon || $TMPDIR/accd "$config"
        return "$_resetRc"
      fi
      [ .${2-} = .a ] && rm $dataDir/logs/write.log $dataDir/logs/ps-blacklist.log 2>/dev/null || :
      print_config_reset
      ! $restartDaemon || $TMPDIR/accd --init $config
      return 0
    ;;

    # print default config
    d|--print-default)
      . $defaultConfig
      # $2 is UNSET for the long forms (`acc -s --print`, `acc -s --print-default`), and acc.sh
      # is under `set -eu` from misc_stuff by the time it dispatches here, so a bare
      # "${2//,/|}" aborts the command with "parameter not set" instead of printing anything.
      # acc.sh's own -sp/-sd wrappers hide it by passing "${2-.*}"; the long forms pass nothing.
      # Same guard acca.sh already carries (rc7/F7). Empty still falls back to "." below.
      two="${2-}"; two="${two//,/|}"
      . $execDir/print-config.sh ns | { grep -E "${two:-.}" | more; } || :
      return 0
    ;;

    # print current config
    p|--print)
      two="${2-}"; two="${two//,/|}"   # unset $2 under set -u: see --print-default above
      . $execDir/print-config.sh | { grep -E "${two:-.}" | more; } || :
      return 0
    ;;

    # set charging switch
    s|--charging*witch)
      _cfgKeys=charging_switch
      IFS=$'\n'
      PS3="$(print_choice_prompt)"
      print_ss_
      . $execDir/select.sh
      select_ charging_switch $(print_auto; sort -u $TMPDIR/ch-switches; print_exit)
      [ ${charging_switch:-x} != $(print_exit) ] || exit 0
      [ ${charging_switch:-x} != $(print_auto) ] || charging_switch=
      case "${charging_switch:-x}" in
        "$(print_exit)") exit 0;;
        "$(print_auto)") charging_switch=;;
        */*)
          case "$charging_switch" in
            */*) charging_switch="$charging_switch --";;
          esac
        ;;
      esac
      unset IFS
    ;;

    # print switches
    s:|--charging*witch:)
      sort -u $TMPDIR/ch-switches 2>/dev/null || :
      return 0
    ;;

    s::|-ss::|--charging*witch::)
      sort $dataDir/logs/working-switches.log 2>/dev/null | nl -s ") " -w 2 -v 1 || :
      return 0
    ;;

    # set charging current
    c|--current)
      _cfgKeys=mcc
      # Reject a non-numeric milliamp value BEFORE it reaches the config. `acc -sc abc` stored
      # cooldownCurrent=(abc) verbatim: the setter's own range check only guards numbers, and
      # nothing downstream re-validates, so a typo became a live setting that the daemon then
      # fed to raw arithmetic. Empty and "-" are the documented "unset" forms and still pass.
      case "${2-}" in
        ''|-) ;;
        *[!0-9]*) echo "Charging current must be a whole number of mA (or '-' to unset)." >&2; return 3;;
      esac
      set_ch_curr ${2-}
    ;;

    # set charging voltage
    v|--voltage)
      _cfgKeys=mcv
      shift
      # Same guard for voltage. `acc -sv abc` stored maxChargingVoltage=(3700 abc...) and a
      # typo'd voltage becomes a value ACC writes to a real charge node. The accepted forms are
      # a bare mV number, "-", empty, or a node spec (path::min::max), so require that the
      # argument contain at least one digit rather than demanding all-digits.
      case "${1-}" in
        ''|-) ;;
        *[0-9]*) ;;
        *) echo "Charging voltage must contain a number (mV, a node spec, or '-' to unset)." >&2; return 3;;
      esac
      set_ch_volt "$@"
    ;;

    # set language
    l|--lang)
      _cfgKeys=lang
      IFS=$'\n'
      PS3="$(print_choice_prompt)"
      . $execDir/select.sh
      eval 'select_ _lang \
        $(for file in $(ls -1 $execDir/strings.sh $execDir/translations/*/strings.sh); do \
          sed -n 1p $file | sed "'s/# /- /p'" | grep -v "' .$language.'" | sort -u; \
        done; \
        print_exit)'
      lang=${_lang#*\(}
      [ $lang != $(print_exit) ] || exit 0
      lang=${lang%\)*}
      unset IFS
    ;;

    *)
      if [ -f "${1:-//}" ]; then
        # import config
        # Per-process staging file. $TMPDIR/.tmp is a generic name that acc.sh's
        # edit() also used as its own scratch, and this path hands that very file
        # to edit() - so the import destroyed the config it was building. Keeping
        # a distinct name here means the two can never be the same file even if
        # one of them is changed again later.
        ( cfg_lock "$config" || exit 1
        # Keep the stage beside the destination so publishing is one atomic rename.
        _imp=$config.import.$$.tmp
        cat "$config" > "$_imp" || exit 1
        dos2unix < "$1" | grep -Ev '^:|=""$' >> "$_imp" || :
        dos2unix < "$1" | grep '^:' | while IFS= read -r line; do
          $TMPDIR/acca "$_imp" --config a "$line" || exit 1
        done || { rm -f "$_imp"; exit 1; }
        $TMPDIR/acca "$_imp" --set dummy= || { rm -f "$_imp"; exit 1; }
        # only overwrite the live config if the staged one actually has content;
        # an empty staging file must never be allowed to become the config
        if [ -s "$_imp" ] && cfg_parses "$_imp"; then
          mv -f "$_imp" "$config" || { rm -f "$_imp"; exit 1; }
          echo "✅"
        else
          rm -f $_imp
          echo "Import produced an empty config - your existing settings were left alone."
          exit 1
        fi
        )
        return $?
      else
        # A path that does not exist is a typo, not a request to print the
        # config. rc20 and earlier dumped the config and returned 0, so a
        # mistyped restore looked exactly like a successful one.
        case "${1-}" in
          */*)
            echo "No such config file: $1"
            return 1
          ;;
        esac
        # print current config (full)
        . $execDir/print-config.sh | more
        return 0
      fi
    ;;

  esac

  # check whether a daemon restart is required (to restore defaults)
  if { [ ".${chargingSwitch[0]-x}" != .x ] \
    && [ ".${s-${charging_switch-x}}" != .x ]; } \
    || [ ".${cw-${current_workaround-x}}" != .x ]
  then
    ! daemon_ctrl stop || restartDaemon=true
  fi > /dev/null

  # update config.txt
  . $execDir/write-config.sh "set:$_cfgKeys" || setRc=$?
  # The set is now COMPLETE: nodes written and the config published. Until this point a daemon tick
  # could see the marker already up while still holding the pre-set config, conclude the user had
  # cleared a cap, and run the release path - deleting the marker mid-apply and restoring every node
  # it had just capped. That is why a cap could land in config, read as active in AccA, and throttle
  # nothing. `acc -s` takes no lock, so the daemon needs an explicit signal that a set is in flight.
  # RE-ASSERT the marker now that the config is published, then drop the mutex.
  #
  # Checking the mutex before the destructive rm was not enough, and could never have been: a daemon
  # tick that entered its release branch BEFORE the mutex existed is already committed, and no test
  # placed later in that path can un-commit it. Measured 3 losses in 30 cycles with the guard in
  # place, against 1 in 6 without it - narrower, not closed.
  #
  # What IS final is the config. Until write-config publishes, the daemon holds a config with no cap
  # and its release branch is live; once the cap is in the config that branch can never run again,
  # because it is gated on maxChargingCurrent[0] being empty. So re-asserting the marker here, after
  # publish, is the first moment the assertion cannot be undone. It is idempotent, it only ever runs
  # when the config actually carries a cap, and it costs one touch.
  _rcfg=$(sed -n 's/^maxChargingCurrent=(//p' ${config:-/data/adb/vr25/acc-data/config.txt} 2>/dev/null | cut -d' ' -f1 | tr -d ')')
  if [ -n "$_rcfg" ]; then
    touch $TMPDIR/.mcc-custom 2>/dev/null || :
  fi
  rm -f $TMPDIR/.mcc-settling $TMPDIR/.mcv-settling 2>/dev/null || :

  # Now the answer is honest: the nodes were written and the config is on disk.
  if ${_spTick:-false}; then
    if [ "$setRc" -eq 0 ]; then
      echo "✅"
    else
      # setRc carries a REFUSED SETTING as well as a failed publish - an unsupported voltage node
      # sets it while the capacity limits beside it were stored perfectly well. Naming the config
      # write as the cause was therefore wrong in the commonest case. Say what is certain.
      echo "One or more settings could not be applied or saved; see the error above." >&2
    fi
  fi

  if $restartDaemon; then
    if $initDaemon || [ ".${cw-${current_workaround-x}}" != .x ]; then
      $TMPDIR/accd --init $config
    else
      $TMPDIR/accd $config
    fi
  fi
  return "$setRc"
}
