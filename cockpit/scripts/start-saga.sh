#!/bin/zsh
# Starts the .NET Pastry order saga on :5080 unless it already answers.
source ${0:A:h}/env.sh
if curl -s -o /dev/null --max-time 2 http://localhost:5080/orders/none; then echo "Saga app already running on :5080"; exit 0; fi
cd $SAMPLES/pastry-order-saga/app && nohup dotnet run --urls http://localhost:5080 > $LOGS/saga.log 2>&1 &
for i in {1..60}; do curl -s -o /dev/null --max-time 1 http://localhost:5080/orders/none && { echo "Saga app up on :5080"; exit 0; }; sleep 1; done
echo "Saga app did not start, see $LOGS/saga.log"; exit 1
