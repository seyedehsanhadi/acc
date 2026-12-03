#!/system/bin/sh
D=${execDir:-${0%/*}/../../install}
W=$(mktemp -d "${TMPDIR:-/tmp}/idle-thermal.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
P=0 F=0
check(){ if "$@"; then P=$((P+1)); else echo "FAIL $*"; F=$((F+1)); fi; }
block=$(sed -n '/^        if \$xIdle && /,/^        # enable charging under/p' "$D/accd.sh" | sed '$d')
[ -n "$block" ] || exit 2
eval "$(sed -n '/^  _thermal_hold_active() {/,/^  }/p' "$D/accd.sh")"
temperature_now(){ echo "$reading"; }
_le_pause_cap(){ return 0; }
enable_charging(){ writes=$((writes+1)); }
disable_charging(){ writes=$((writes+1)); }
temperature=(35 40 35 50)
tick(){ eval "$block
fi"; }
xIdle=true; xIdleCount=0; writes=0; reading=450; mtReached=false
tick
check test "$writes" = 0
check test "$xIdle" = true
check test "$mtReached" = true
reading=370; tick
check test "$writes" = 0
reading=350; tick
check test "$writes" = 2
check test "$xIdle" = false
check test "$xIdleCount" = 1
xIdle=true; writes=0; mtReached=false; reading=370; tick
check test "$writes" = 2
echo "idle-retry-thermal: $P passed, $F failed"
[ "$F" = 0 ]
