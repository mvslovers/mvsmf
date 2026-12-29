#!/bin/sh
# Sessions of guide/ug-data.typ, section "When Another Request Is Writing".
#
#   MVSMF_URL=http://localhost:8080 MVSMF_USER=... MVSMF_PASS=... sh capture/data-busy.sh
#
# The script submits two batch jobs that hold a data set, one with DISP=OLD
# and one with DISP=SHR, so it runs on a throwaway system only. It needs the
# procedure ASMFCLG, and a user ID as in capture/data.sh. It creates
# $MVSMF_USER.DEMO.PDS and $MVSMF_USER.DEMO.SEQ, and deletes them at the start
# and at the end.

. "$(dirname "$0")/lib.sh"

DS="$MVSMF_URL/zosmf/restfiles/ds"
AUTH="$MVSMF_USER:$MVSMF_PASS"

req() { curl -s -u "$AUTH" "$@"; }

drop() {
	for n in PDS SEQ; do
		req -o /dev/null -X DELETE "$DS/$MVSMF_USER.DEMO.$n"
	done
}

# hold TAG DISP -- a job that holds DEMO.SEQ with DISP=DISP for 40 seconds and
# takes no write lock
hold() {
	tag=$1
	disp=$2
	{
		printf '%s\n' \
			"//HOLD$tag JOB (ACCT),'HOLD',CLASS=A,MSGCLASS=H" \
			'//S       EXEC ASMFCLG' \
			'//ASM.SYSIN DD *' \
			'HOLD     CSECT' \
			'         SAVE  (14,12)' \
			'         BALR  12,0' \
			'         USING *,12' \
			'         ST    13,SAVE+4' \
			'         LA    13,SAVE' \
			"         WTO   'DEMO $tag HELD'" \
			'         STIMER WAIT,BINTVL=TIME' \
			'         L     13,SAVE+4' \
			'         RETURN (14,12),RC=0' \
			"TIME     DC    F'4000'" \
			'SAVE     DS    18F' \
			'         END   HOLD' \
			'/*' \
			"//GO.HELD DD DSN=$MVSMF_USER.DEMO.SEQ,DISP=$disp" \
			'//'
	} | req -o /dev/null -X PUT -H 'Content-Type: text/plain' --data-binary @- \
		"$MVSMF_URL/zosmf/restjobs/jobs"
	i=0
	while [ $i -lt 60 ]; do
		req "$MVSMF_URL/zosmf/restconsoles/v1/log?timeRange=2m" |
			grep -q "DEMO $tag HELD" && return 0
		sleep 2
		i=$((i + 1))
	done
	echo "the job HOLD$tag does not hold the data set" >&2
	exit 1
}

drop
for spec in 'PDS PO 5' 'SEQ PS 0'; do
	set -- $spec
	req -o /dev/null -X POST -H 'Content-Type: application/json' \
		-d "{\"dsorg\":\"$2\",\"recfm\":\"FB\",\"lrecl\":80,\"blksize\":3120,\"alcunit\":\"TRK\",\"primary\":1,\"secondary\":1,\"dirblk\":$3}" \
		"$DS/$MVSMF_USER.DEMO.$1"
done
printf 'MEMBER HELLO\n' | req -o /dev/null -X PUT -H 'Content-Type: text/plain' \
	--data-binary @- "$DS/$MVSMF_USER.DEMO.PDS(HELLO)"

# ---- 1. a slow upload into the library, and what others get meanwhile ----

ses ug-data/d-busy-slow.txt "$(cat <<'EOT'
for i in $(seq 1 25); do echo "LINE $i"; sleep 1; done |
  curl -s -u "$MVSMF_USER:$MVSMF_PASS" -X PUT \
  -H 'Content-Type: text/plain' -H 'Expect:' -T - \
  -w 'HTTP %{http_code} after %{time_total} seconds\n' \
  "$MVSMF_URL/zosmf/restfiles/ds/$MVSMF_USER.DEMO.PDS(BIG)"
EOT
)" &
sleep 3

ses ug-data/d-busy-put.txt "$(cat <<'EOT'
printf 'NEW TEXT\n' | curl -si -u "$MVSMF_USER:$MVSMF_PASS" -X PUT \
  -H 'Content-Type: text/plain' --data-binary @- \
  -w '\n%{time_total} seconds\n' \
  "$MVSMF_URL/zosmf/restfiles/ds/$MVSMF_USER.DEMO.PDS(HELLO)"
EOT
)"

ses ug-data/d-busy-read.txt "$(cat <<'EOT'
curl -s -u "$MVSMF_USER:$MVSMF_PASS" \
  -w 'HTTP %{http_code} after %{time_total} seconds\n' \
  "$MVSMF_URL/zosmf/restfiles/ds/$MVSMF_USER.DEMO.PDS(HELLO)"
EOT
)"
wait

ses ug-data/d-busy-again.txt "$(cat <<'EOT'
printf 'NEW TEXT\n' | curl -s -u "$MVSMF_USER:$MVSMF_PASS" -X PUT \
  -H 'Content-Type: text/plain' --data-binary @- \
  -w 'HTTP %{http_code} after %{time_total} seconds\n' \
  "$MVSMF_URL/zosmf/restfiles/ds/$MVSMF_USER.DEMO.PDS(HELLO)"
EOT
)"

# ---- 2. a batch job holds the data set, without the write lock -----------

for spec in 'OLD OLD d-busy-old' 'SHR SHR d-busy-shr'; do
	set -- $spec
	hold "$1" "$2"
	ses "ug-data/$3.txt" "$(cat <<'EOT'
printf 'NEW TEXT\n' | curl -s -u "$MVSMF_USER:$MVSMF_PASS" -X PUT \
  -H 'Content-Type: text/plain' --data-binary @- \
  -w '\nHTTP %{http_code}\n' \
  "$MVSMF_URL/zosmf/restfiles/ds/$MVSMF_USER.DEMO.SEQ"
EOT
)"
	sleep 45
done

drop
