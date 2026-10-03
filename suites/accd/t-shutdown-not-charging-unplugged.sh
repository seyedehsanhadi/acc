ID=t-shutdown-not-charging-unplugged
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

execDir=${execDir:-/data/adb/vr25/acc}
AD=$execDir/accd.sh
_FN=$(sed -n '/^  _sd_unplugged() {/,/^  }/p' "$AD")
[ -n "$_FN" ] || { no "no _sd_unplugged in accd.sh"; fin; }

u(){ # $1 status  $2 online-rc
  ( eval "$_FN"
    eval "online(){ return $2; }"
    not_charging(){ case "${1-}$S" in Discharging*|Discharging) [ "$S" = Discharging ];; *) [ "$S" = Discharging ] || [ "$S" = Idle ];; esac; }
    S=$1; _sd_unplugged && echo Y || echo N )
}
[ "$(u Discharging 0)" = Y ] && ok "Discharging counts as unplugged" || no "Discharging not counted"
[ "$(u Idle 1)" = Y ] && ok "Oplus 'Not charging' with the cable out counts as unplugged" || no "Not charging + offline still blocks the low-battery shutdown"
[ "$(u Idle 0)" = N ] && ok "Not charging with the cable in is NOT unplugged (paused or charger mode)" || no "a plugged, paused phone would be powered off"
[ "$(u Charging 1)" = N ] && ok "Charging is never unplugged" || no "a charging phone counted as unplugged"
_NP=$(sed -n '/^  _sd_nap() {/,/^  }/p' "$AD")
[ -n "$_NP" ] || { no "no _sd_nap in accd.sh"; fin; }
n(){ ( eval "$_NP"; BC=$2; batt_cap(){ echo $BC; }; idleDelay=600; capacity=($1 101 85 90 false); _sd_nap ) 2>/dev/null; }
[ "$(n 10 12)" = 60 ] && ok "within 3% of shutdown_capacity the unplugged nap is 60 s" || no "near the shutdown level it still naps $(n 10 12) s"
[ "$(n 10 30)" = 600 ] && ok "far above it the nap stays 600 s (no extra wakeups)" || no "far above shutdown it naps $(n 10 30) s"
[ "$(n 0 2)" = 600 ] && ok "shutdown disabled (0) never shortens the nap" || no "sc=0 shortened the nap"
[ "$(n 3400 3500)" = 600 ] && ok "a millivolt shutdown level keeps the normal nap" || no "mV shutdown -> $(n 3400 3500)"
grep -c '_nap_idle \$(_sd_nap)' "$AD" | grep -qx 2 && ok "both unplugged nap sites use it" || no "a nap site still uses the fixed 600 s"
fin
