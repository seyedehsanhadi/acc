#!/system/bin/sh
# prioritizeBattIdleMode=true must find an IDLE switch before settling for one that drains.
# Field report (a22x, SM-A226B, mt6833): batt_slate_mode and batt_full_capacity stop charging by
# draining 100-290 mA while plugged; MTK current_cmd idles. Upstream picked current_cmd, the fork
# took the first stopper.

ID=t-idle-first
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

execDir=${execDir:-/data/adb/vr25/acc}
MF=$execDir/misc-functions.sh
[ -f "$MF" ] || { no "misc-functions.sh not found"; fin; }
_src=$(sed -n '/^at_or_above_pause() {/,/^}/p;/^hand_back_or_hold() {/,/^}/p;/^release_unowned_probes() {/,/^}/p;/^cycle_switches() {/,/^}/p;/^cycle_switches_off() {/,/^}/p' "$MF" | tr -d '\r')
[ -n "$BASH_VERSION" ] && _src=$(printf '%s\n' "$_src" | sed 's/read -A/read -a/g')
printf '%s\n' "$_src" | grep -q '^cycle_switches_off() {' || { no "could not extract cycle_switches_off"; fin; }

W=${TMPDIR:-/data/local/tmp}/t-idle-first.$$
trap 'rm -rf "$W"' EXIT

run(){
  local _pbim=$1 _list=$2 _pre=$3 _cap=${4:-50}
  rm -rf $W; mkdir -p $W/x || return
  echo 1 > $W/slate; echo 100 > $W/fullcap; echo 3000000 > $W/cmax; echo on > $W/cmd
  : > $W/ch-switches
  for _c in $_list; do
    case $_c in
      slate)   echo "$W/slate 1 0" >> $W/ch-switches;;
      fullcap) echo "$W/fullcap 100 pcap" >> $W/ch-switches;;
      cmax)    echo "$W/cmax 3000000 0" >> $W/ch-switches;;
      cmd)     echo "$W/cmd on off" >> $W/ch-switches;;
    esac
  done
  : > $W/x/write-config.sh
  case "$_pre" in marker) : > $W/.idle-pass-done;; esac
  ( set +e +u
    TMPDIR=$W dataDir=$W execDir=$W/x
    st(){ if [ "$(cat $W/slate)" = 0 ] || [ "$(cat $W/fullcap)" != 100 ] || [ "$(cat $W/cmax)" = 0 ]; then echo Discharging
          elif [ "$(cat $W/cmd)" = off ]; then echo Idle; else echo Charging; fi; }
    current_now(){ case $(st) in Discharging) echo -150000;; Idle) echo 0;; *) echo 1500000;; esac; }
    not_charging(){ local s=$(st); [ "$s" = Charging ] && return 1; [ -z "${1-}" ] || [ "$1" = "$s" ]; }
    flip_sw(){ set -- ${chargingSwitch[@]}; local v; [ "$flip" = off ] && v=$3 || v=$2; [ "$v" = pcap ] && v=80; echo $v > $1; return 0; }
    flip_sw_w(){ flip=$1; flip_sw; }
    eval "$(printf '%s\n' "$_src" | sed 's/flip_sw \$1/flip_sw_w $1/; s/flip_sw on/flip_sw_w on/g')"
    journal_arm(){ :; }; journal_disarm(){ :; }; journal_blacklisted(){ return 1; }
    kernel_owned_level_switch(){ return 1; }; in_charger_mode(){ [ "${CHGMODE:-0}" = 1 ]; }
    batt_cap(){ echo $_cap; }; volt_now(){ echo 3900; }
    _wlog(){ :; }; isAccd=true; acc_t=false
    prioritizeBattIdleMode=$_pbim; chargingSwitch=()
    currFile=$W/curr; [ "$_pre" = dummy ] && currFile=$W/.dummy-mcc
    probePending=$W/.probe-pending; echo x > $probePending
    loopDelay=(0 0); capacity=(5 101 70 75 false)
    cycle_switches_off >/dev/null 2>&1
    echo "${chargingSwitch[*]-}" > $W/picked
  ) 2>/dev/null
  _pick=$(sed "s|$W/||; s| .*||" $W/picked 2>/dev/null)
  _left=$( [ "$(cat $W/slate)" = 0 ] && printf 'slate '; [ "$(cat $W/fullcap)" != 100 ] && printf 'fullcap '; [ "$(cat $W/cmax)" = 0 ] && printf 'cmax '; [ "$(cat $W/cmd)" = off ] && printf 'cmd ' )
}

run true "slate fullcap cmax cmd"
[ "$_pick" = cmd ] && ok "idle mode: MTK current_cmd adopted over the draining switches listed before it" \
  || no "idle mode picked '$_pick' although current_cmd idles"
[ "$_left" = "cmd " ] && ok "every draining candidate handed back; only the adopted switch is cut" \
  || no "left cut after the sweep: '$_left'"
[ -f $W/.idle-pass-done ] && ok "the idle pass marks itself done for this plug" || no "idle pass left no marker"

run false "slate fullcap cmax cmd"
[ "$_pick" = slate ] && ok "prioritizeBattIdleMode=false: first stopper adopted, as before" \
  || no "prioritizeBattIdleMode=false changed the pick to '$_pick'"
[ ! -f $W/.idle-pass-done ] && ok "no idle pass runs when idle mode is off" || no "idle pass ran with idle mode off"

run true "slate fullcap cmax"
[ "$_pick" = slate ] && ok "no idle switch exists: falls back to the first stopper (discharge-only phones still lock)" \
  || no "discharge-only phone picked '$_pick'"
[ "$_left" = "slate " ] && ok "fallback leaves only the adopted switch cut" || no "fallback left cut: '$_left'"

run true "slate fullcap cmax cmd" marker
[ "$_pick" = slate ] && ok "idle pass runs once per plug: with the marker set the strict pass decides" \
  || no "idle pass repeated within one plug (picked '$_pick')"

CHGMODE=1 run true "slate fullcap cmax cmd"
[ ! -f $W/.idle-pass-done ] && ok "offline charging mode: the idle pass never runs (a cut there powers the phone off)" \n  || no "idle pass ran in offline charging mode"

run true "slate fullcap cmax cmd" dummy
[ "$_pick" = slate ] && ok "no current sensor: idle pass skipped, never a blind idle verdict" \
  || no "blind phone ran the idle pass (picked '$_pick')"

run true "fullcap cmax slate"
[ "$_pick" = fullcap ] && ok "firmware %-limits and current caps are not judged by the fast idle pass; list order is restored for the strict pass" \
  || no "idle pass disturbed the strict pass order (picked '$_pick')"

run true "slate fullcap cmax cmd" "" 76
[ "$_pick" = cmd ] && [ "$_left" = "cmd " ] && ok "at the pause level the idle pass still hands back drains, so a held cut cannot hide the idle switch" \n  || no "at the pause level: picked $_pick, left cut $_left"

run true "slate fullcap"
[ "$_pick" = slate ] && ok "a failed idle pass puts the candidate order back, so the strict pick is what it was before" \
  || no "failed idle pass reordered the list: strict pass picked '$_pick' instead of slate"

grep -q '\.idle-pass-done' "$execDir/accd.sh" 2>/dev/null \
  && ok "accd clears the idle-pass marker on a real cable removal" || no "idle-pass marker never cleared on unplug"
fin
