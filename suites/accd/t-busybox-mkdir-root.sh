#!/system/bin/sh

ID=t-busybox-mkdir-root
P=0; F=0
ok(){ P=$((P+1)); echo "  PASS  $*"; }
no(){ F=$((F+1)); echo "  FAIL  $*"; }
fin(){ echo "$ID: $P passed, $F failed"; [ "$F" -eq 0 ] && exit 0 || exit 1; }

ARM=${ARM:-${execDir:-/data/adb/vr25/acc}}
ROOT=${ROOT:-}
W=${W:-/data/local/tmp/t-bb-mkdir}
rm -rf "$W"; command mkdir -p "$W/bad" "$W/sys" "$W/bb" "$W/good" || exit 2
trap 'rm -rf "$W"' EXIT
REAL=$(command -v mkdir)

printf '%s\n' '#!/bin/sh' 'for a; do case $a in /*) echo "mkdir: can'"'"'t create directory '"'"'/'"'"': Invalid argument" >&2; exit 1;; esac; done' "exec $REAL \"\$@\"" > "$W/bad/mkdir"
printf '%s\n' '#!/bin/sh' "exec $REAL \"\$@\"" > "$W/sys/mkdir"
chmod 755 "$W/bad/mkdir" "$W/sys/mkdir"
printf '%s\n' '#!/bin/sh' 'GOOD=1' "exec $REAL \"\$@\"" > "$W/good/mkdir"
chmod 755 "$W/good/mkdir"

G=$(grep -m1 '^ *if ! mkdir -p /dev 2>/dev/null' "$ARM/setup-busybox.sh" | sed 's/^ *//')
L=$(grep -m1 'busybox_dir/mkdir -p /dev' "$ARM/setup-busybox.sh" | sed 's/^ *//')
[ -n "$G" ] && ok "setup-busybox.sh has the mkdir guard" || no "setup-busybox.sh has no mkdir guard"
[ -n "$L" ] && ok "setup-busybox.sh has the applet-link repair" || no "setup-busybox.sh has no applet-link repair"
Gt=$(printf '%s' "$G" | sed "s|/system/bin/mkdir|$W/sys/mkdir|g")
Gn=$(printf '%s' "$G" | sed "s|/system/bin/mkdir|$W/nosys/mkdir|g")
Lt=$(printf '%s' "$L" | sed "s|/system/bin/mkdir|$W/sys/mkdir|g")

r=$( PATH=$W/bad:$PATH; eval "$Gt"; mkdir -p "$W/t1/a/b" 2>/dev/null && [ -d "$W/t1/a/b" ] && echo y )
[ "$r" = y ] && ok "broken busybox mkdir: guard routes to the system mkdir" || no "broken busybox mkdir: mkdir -p still fails"

r=$( PATH=$W/good:$PATH; eval "$Gt"; command -V mkdir 2>/dev/null | grep -q function && echo fn || echo none )
[ "$r" = none ] && ok "working mkdir: guard changes nothing" || no "working mkdir: guard defined a function"

r=$( PATH=$W/bad:$PATH; eval "$Gn"; rc=$?; command -V mkdir 2>/dev/null | grep -q function && echo "fn$rc" || echo "none$rc" )
[ "$r" = none0 ] && ok "no system mkdir: guard leaves mkdir alone and returns 0" || no "no system mkdir: got $r"

cp "$W/bad/mkdir" "$W/bb/mkdir"
( busybox_dir=$W/bb; eval "$Lt" )
"$W/bb/mkdir" -p "$W/t2/x" 2>/dev/null && [ -d "$W/t2/x" ] && ok "broken applet link is repointed to the system mkdir" || no "broken applet link not repaired"

cp "$W/good/mkdir" "$W/bb/mkdir"
( busybox_dir=$W/bb; eval "$Lt" )
grep -q GOOD=1 "$W/bb/mkdir" && ok "working applet link is left untouched" || no "working applet link was changed"

before(){ [ -n "$1" ] || return 1; awk -v g="$1" -v m="$2" 'index($0,g){if(!s)s=NR} index($0,m)&&!t{t=NR} END{exit !(s&&t&&s<t)}' "$3"; }
before "$G" 'mkdir -p $busybox_dir' "$ARM/setup-busybox.sh" && ok "setup-busybox.sh: guard precedes its first mkdir" || no "setup-busybox.sh: guard after its first mkdir"
before "$G" 'mkdir -p $TMPDIR $dataDir' "$ARM/service.sh" && ok "service.sh: guard precedes the boot mkdir" || no "service.sh: guard missing before the boot mkdir"
if [ -n "$ROOT" ] && [ -f "$ROOT/install.sh" ]; then
  before "$G" 'mkdir -p $data_dir/logs' "$ROOT/install.sh" && ok "install.sh: guard precedes the log mkdir" || no "install.sh: guard missing before the log mkdir"
  for f in install/uninstall.sh install-online.sh install-tarball.sh; do
    grep -qF "$L" "$ROOT/$f" && ok "$f carries the applet-link repair" || no "$f lacks the applet-link repair"
  done
fi
fin
