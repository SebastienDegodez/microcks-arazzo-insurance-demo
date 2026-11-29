#!/bin/zsh
# Imports every sample of cockpit/samples, then the contracts of the insurance demo (same Microcks), so a reset
# never loses them.
source ${0:A:h}/env.sh
for s in seed-samples.sh seed-saga.sh; do echo "== $s"; zsh $COCKPIT/scripts/$s; done
echo "== insurance contracts"; $REPO/scripts/import-contracts.sh
