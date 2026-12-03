#!/system/bin/sh
# Coupled controls, final readback and honest restoration footer.
exec sh "$(dirname "$0")/t-restore-transaction.sh"
