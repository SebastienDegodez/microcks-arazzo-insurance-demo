#!/bin/zsh
source ${0:A:h}/env.sh
tail -n 40 $LOGS/saga.log
