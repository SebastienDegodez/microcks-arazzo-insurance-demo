#!/bin/zsh
# Starts a second saga instance on :5081 that forgets to release the stock (--Saga:Compensate=false).
source ${0:A:h}/env.sh
if curl -s -o /dev/null --max-time 2 http://localhost:5081/orders/none; then echo "Buggy saga already running on :5081"; exit 0; fi
cd $SAMPLES/pastry-order-saga/app && dotnet build -nologo -v q > $LOGS/saga-buggy-build.log 2>&1
nohup dotnet run --no-build --urls http://localhost:5081 --Saga:Compensate=false > $LOGS/saga-buggy.log 2>&1 &
for i in {1..60}; do curl -s -o /dev/null --max-time 1 http://localhost:5081/orders/none && { echo "Buggy saga up on :5081 (no compensation)"; exit 0; }; sleep 1; done
echo "Buggy saga did not start, see $LOGS/saga-buggy.log"; exit 1
