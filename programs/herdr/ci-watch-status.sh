# herdr runs this every few seconds: a failure here must never reach the tab bar.
# Only units the watcher marked as watching a run; landing, waiting for runs and delivering are not shown.
n=$(systemctl --user show -p StatusText --value 'ci-watch-*' 2>/dev/null | grep -c '^watching' || true)
if [ "${n:-0}" -gt 0 ]; then
  echo "CI ⏳$n"
fi
