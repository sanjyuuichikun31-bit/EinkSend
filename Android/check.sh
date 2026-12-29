#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
D=app/src/main/java/local/einksend/preview
mkdir -p local-build
javac -d local-build QRTest.java TicketTest.java SleepTest.java Test.java "$D"/{ReceivePolicy,PairQR,LanServer,Pairing,Storage,Resume}.java
run_test(){ java -ea -cp local-build local.einksend.preview."$1" "${@:2}"; }
run_test SleepTest
run_test TicketTest |tee local-build/ticket-test.txt
python3 verifyqr.py "$(tail -1 local-build/ticket-test.txt)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
run_test Test "$tmp"
