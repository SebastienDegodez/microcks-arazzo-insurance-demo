#!/bin/zsh
# Starts Microcks for the cockpit: MongoDB (docker), the app on 8080, the Arazzo minion on 8082 and the web UI on 5173.
# The jars and the web UI come from $MICROCKS_SRC (v2/arazzo, built with mvn -Pprod -DskipTests install, npm ci in web-ui).
# Usage: start-microcks.sh [--reset]   (--reset drops the demo database first)
source ${0:A:h}/env.sh
# MICROCKS_DB: the database of the demo (its own, apart from the data of earlier feature/arazzo builds)
DB=${MICROCKS_DB:-arazzo-demo-v2}
APP=$MICROCKS_SRC/app/target/quarkus-app/quarkus-run.jar
MINION=$MICROCKS_SRC/minions/arazzo/target/quarkus-app/quarkus-run.jar
[[ -f $APP && -f $MINION ]] || { echo "Microcks jars not found under $MICROCKS_SRC: build v2/arazzo or set MICROCKS_SRC"; exit 1; }
if docker ps -a --format '{{.Names}}' | grep -qx microcks-arazzo-mongo; then
  docker start microcks-arazzo-mongo >/dev/null
else
  docker run -d --name microcks-arazzo-mongo -p 27017:27017 mongo:4.4.29 >/dev/null
fi
until docker exec microcks-arazzo-mongo mongo --quiet --eval 'db.runCommand({ping:1}).ok' 2>/dev/null | grep -q 1; do sleep 1; done
if [[ "$1" == "--reset" ]]; then
  docker exec microcks-arazzo-mongo mongo --quiet $DB --eval 'db.dropDatabase()' >/dev/null
  echo "Database $DB dropped"
fi
for port in 8080 8082 5173; do
  pid=$(lsof -tiTCP:$port -sTCP:LISTEN)
  [[ -n "$pid" ]] && { echo "Port $port already in use by $pid, run stop-microcks.sh first"; exit 1; }
done
KEYCLOAK_ENABLED=false WORKFLOW_MINION_URL=http://localhost:8082 MONGODB_DATABASE=$DB \
  nohup java -jar $APP > $LOGS/webapp.log 2>&1 &
nohup java -Dquarkus.http.port=8082 -Dmicrocks.url=http://localhost:8080 -jar $MINION > $LOGS/minion.log 2>&1 &
until curl -sf http://localhost:8080/api/health >/dev/null 2>&1; do sleep 1; done
until curl -s -o /dev/null http://localhost:8082/q/health 2>/dev/null; do sleep 1; done
(cd $MICROCKS_SRC/web-ui/app && MICROCKS_API_URL=http://localhost:8080 nohup npx vite dev --host 127.0.0.1 --port 5173 --strictPort \
  > $LOGS/web-ui.log 2>&1 &)
until curl -s -o /dev/null http://127.0.0.1:5173/ 2>/dev/null; do sleep 1; done
echo "Microcks: http://localhost:8080  ·  Arazzo minion: http://localhost:8082  ·  UI: http://localhost:5173  ·  logs: $LOGS"
