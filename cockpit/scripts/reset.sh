#!/bin/zsh
# Empties the demo database, restarts Microcks and the Arazzo minion, then imports every sample again.
source ${0:A:h}/env.sh
zsh $COCKPIT/scripts/stop-microcks.sh
zsh $COCKPIT/scripts/start-microcks.sh --reset || exit 1
zsh $COCKPIT/scripts/seed-all.sh > $LOGS/seed.log 2>&1 && echo "Samples imported again ($LOGS/seed.log)"
