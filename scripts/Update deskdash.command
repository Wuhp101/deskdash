#!/bin/sh
# Double-click in Finder: runs update-widget.sh beside it in a Terminal window, and waits for a key before closing.
cd "$(dirname "$0")" && ./update-widget.sh
status=$?
echo
[ $status -eq 0 ] && echo "Done." || echo "Stopped: nothing was changed past the step above."
printf "Press Return to close. "
read -r _
exit $status
