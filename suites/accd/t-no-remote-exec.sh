#!/system/bin/sh
D=${execDir:-$(cd "${0%/*}/../../install" && pwd)}
R=${D%/*}
P=0 F=0
check(){ if "$@"; then P=$((P+1)); echo "PASS $*"; else echo "FAIL $*"; F=$((F+1)); fi; }
hits=$(for f in "$D"/*.sh "$R"/*.sh; do
  case "${f##*/}" in build.sh|push.sh|check-syntax.sh|obs.sh|probe-scheduler.sh|acc-hardtest.sh|bt-test.sh|install-online.sh) continue;; esac
  tr -d '\r' < "$f" | grep -nE '(^|[^A-Za-z_-])(curl|wget|aria2c)([^A-Za-z_-]|$)' | sed "s|^|${f##*/}:|"
done)
check test -z "$hits"
[ -z "$hits" ] || echo "$hits"
check test "$(tr -d '\r' < "$D/acc.sh" | grep -c 'install-online')" = 0
check test "$(tr -d '\r' < "$R/build-zip.py" | grep -c "'install-online.sh'")" = 1
out=$(eval "$(tr -d '\r' < "$D/strings.sh" | sed -n '/^print_upgrade_retired() {/,/^}/p')"; print_upgrade_retired)
case "$out" in *"acc -F"*releases*) r=0;; *) r=1;; esac
check test $r = 0
echo "no-remote-exec: $P passed, $F failed"
[ "$F" = 0 ]
