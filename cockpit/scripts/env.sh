# Shared settings of the cockpit scripts, sourced by each of them.
#   MICROCKS_SRC   checkout of the v2/arazzo branch of Microcks, built with mvn -Pprod -DskipTests install
#                  (default: microcks next to this repository)
#   MICROCKS_URL   Microcks (default http://localhost:8080)
COCKPIT=${0:A:h:h}
REPO=${COCKPIT:h}
SAMPLES=$COCKPIT/samples
LOGS=$REPO/.run/cockpit
MICROCKS_SRC=${MICROCKS_SRC:-${REPO:h}/microcks}
MICROCKS_URL=${MICROCKS_URL:-http://localhost:8080}
mkdir -p $LOGS
