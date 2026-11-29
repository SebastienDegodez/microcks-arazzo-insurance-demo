#!/bin/zsh
# Brings the whole cockpit up: Microcks + minion, the saga app, the samples and the cockpit page on :8090.
source ${0:A:h}/env.sh
curl -s -o /dev/null --max-time 2 $MICROCKS_URL/api/health || zsh $COCKPIT/scripts/start-microcks.sh || exit 1
zsh $COCKPIT/scripts/start-saga.sh
zsh $COCKPIT/scripts/seed-all.sh > $LOGS/seed.log 2>&1 && echo "Samples imported ($LOGS/seed.log)"
pgrep -f cockpit/server.py >/dev/null || { nohup python3 -I $COCKPIT/server.py > $LOGS/cockpit.log 2>&1 & sleep 1; }
echo "Cockpit: http://localhost:8090   Microcks: http://localhost:5173/workflows"
