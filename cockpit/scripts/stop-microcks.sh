#!/bin/zsh
# Stops the Microcks app, the Arazzo minion and the web UI, and waits until their ports are free;
# MongoDB keeps running (docker stop microcks-arazzo-mongo).
for port in 8080 8082 5173; do
  pid=$(lsof -tiTCP:$port -sTCP:LISTEN)
  [[ -n "$pid" ]] && kill $pid && echo "Stopped $pid on $port"
done
for i in {1..60}; do
  [[ -z "$(lsof -tiTCP:8080 -sTCP:LISTEN)$(lsof -tiTCP:8082 -sTCP:LISTEN)$(lsof -tiTCP:5173 -sTCP:LISTEN)" ]] && exit 0
  sleep 1
done
for port in 8080 8082 5173; do pid=$(lsof -tiTCP:$port -sTCP:LISTEN); [[ -n "$pid" ]] && kill -9 $pid; done
true
