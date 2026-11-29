#!/bin/zsh
# Runs one planted-bug test of the insurance demo against the running stack and prints Microcks' verdict.
# The test starts the real orchestrator in-process (WebApplicationFactory) with a sabotage DelegatingHandler, opens a
# Microcks session, plays a case until DATA_REVIEW, then asks Microcks to verify the calls: the test is green when the
# verification catches the bug. Usage: insurance-bug.sh <test name>, e.g. AnOrchestratorThatSkipsBodaccIsCaught
source ${0:A:h}/env.sh
[[ -n "$1" ]] || { echo "Usage: insurance-bug.sh <test name>"; exit 2; }
cd $REPO/tests/UnderwritingOrchestrator.WorkflowTests || exit 1
build=()
[[ -f bin/Debug/net10.0/UnderwritingOrchestrator.WorkflowTests.dll ]] && build=(--no-build)
echo "MICROCKS_URL=$MICROCKS_URL dotnet test --filter FullyQualifiedName~$1"
echo
MICROCKS_URL=$MICROCKS_URL DOTNET_CLI_UI_LANGUAGE=en dotnet test $build --nologo --logger "console;verbosity=detailed" \
  --filter "FullyQualifiedName~$1" > $LOGS/insurance-bug.log 2>&1
code=$?
# Keep the verdict Microcks returned (printed by the test) and the outcome of the test.
awk '/(Passed|Failed) UnderwritingOrchestrator/ {print; show=1; next}
     show && /^ *(Verification|Run) #/ {verdict=1}
     show && verdict && NF == 0 {show=0; verdict=0}
     show && verdict {sub(/^ /, ""); print}
     /^(Passed!|Failed!)|Total tests|Passed:|Failed:/ {print}' $LOGS/insurance-bug.log
exit $code
