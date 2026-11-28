#!/usr/bin/env bash
# Runs the whole School Bus Route Tracker on your PC, on ONE Floci (port 4566):
# Ahmed's backend (Schedule & Arrival, signup, login), Ali's Favorites & Alerts,
# Yehia's Route & Stop, and this React frontend on http://localhost:5173.
#
#   bash run-whole-app/run-all.sh           use the Floci that is running (starts it if needed)
#   bash run-whole-app/run-all.sh --fresh   restart Floci first (it keeps nothing), then build everything
#
# The 4 repos must be cloned next to each other in one folder (see README.md,
# "Run the whole app"), each with its .env made from its .env.example.
# Needs: Git Bash (on Windows), Docker, Node.js 20+, the AWS CLI with a "floci" profile.
#
# It never changes a tracked file. It writes only:
#   - school-bus-frontend/.env.local   (git ignores it; the 3 API addresses)
#   - ../test-tokens.txt               (next to the repos, never committed; test tokens)
#   - run-whole-app/logs/              (git ignores it)
# No secret is stored in this script. The seed account passwords are read from
# environment variables or from school-bus-ahmedservice/.env, and never printed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && (pwd -W 2>/dev/null || pwd))"   # C:/... form on Git Bash, because MSYS_NO_PATHCONV=1 is set
FRONT="$(dirname "$HERE")"
ROOT="$(dirname "$FRONT")"
ALI="$ROOT/school-bus-favorites-alerts"
YEHIA="$ROOT/school-bus-route-stop"
AHMED="$ROOT/school-bus-ahmedservice"
TOKENS="$ROOT/test-tokens.txt"
LOGS="$HERE/logs"
COMPOSE="$HERE/ahmed-backend.compose.yml"
FLOCI=floci-floci-1
TRIP='trip:route-demo-maadi:morning'

export AWS_PROFILE=${AWS_PROFILE:-floci}
export MSYS_NO_PATHCONV=1
mkdir -p "$LOGS"

step() { printf '\n========== %s\n' "$1"; }
fail() { printf 'FAILED: %s\n' "$1"; exit 1; }
# Run a command, keep its full output in a log file, show the last lines.
logged() { local name=$1; shift; "$@" >"$LOGS/$name.log" 2>&1; local rc=$?; tail -n 4 "$LOGS/$name.log"; return $rc; }
# Read KEY=value from a file without printing it.
read_key() { grep -m1 "^$2=" "$1" 2>/dev/null | cut -d= -f2-; }

# ---------------------------------------------------------------------------
step "1. Docker and Floci"
docker info >/dev/null 2>&1 || fail "Docker is not running. Start Docker Desktop."
for repo in "$ALI" "$YEHIA" "$AHMED"; do
  [ -d "$repo" ] || fail "$repo is missing. Clone the 4 repos into one folder (README.md, Run the whole app)."
done
[ -f "$ALI/.env" ] || fail "school-bus-favorites-alerts/.env is missing. Copy its .env.example to .env and fill it in."
if grep -q "$(printf '\r')" "$AHMED/scripts/compose-start.sh"; then
  fail "Ahmed's .sh files have Windows line endings. Clone his repo again with: git clone -c core.autocrlf=false https://github.com/ACode00/school-bus-ahmedservice.git"
fi
aws configure get endpoint_url >/dev/null 2>&1 || fail "AWS CLI profile '$AWS_PROFILE' is missing (README.md, Run the whole app, step 1)."
if ! docker inspect "$FLOCI" >/dev/null 2>&1; then
  echo "Starting Floci with school-bus-favorites-alerts/infra/floci/docker-compose.yml"
  docker compose -p floci -f "$ALI/infra/floci/docker-compose.yml" up -d >/dev/null || fail "Floci did not start"
fi
if [ "${1:-}" = "--fresh" ]; then
  echo "Restarting Floci (all Floci data is cleared)"
  docker restart "$FLOCI" >/dev/null
fi
[ "$(docker inspect -f '{{.State.Running}}' $FLOCI)" = "true" ] || docker start "$FLOCI" >/dev/null
for i in $(seq 1 60); do
  curl -sf http://localhost:4566/_floci/health >/dev/null 2>&1 && break
  curl -s -o /dev/null -w '%{http_code}' http://localhost:4566/ 2>/dev/null | grep -qv '^000$' && break
  sleep 2
done
aws sts get-caller-identity >/dev/null 2>&1 || fail "Floci does not answer on port 4566."
echo "Docker up, Floci up on port 4566 (one Floci: $(docker ps --filter ancestor=floci/floci --format '{{.Names}}' | tr '\n' ' '))"

# ---------------------------------------------------------------------------
step "2. Ahmed's backend and worker, his provisioning and his seed"
# The seed accounts: from the environment if set, else from Ahmed's .env.
for r in ADMIN SUPERVISOR PARENT; do
  for f in NAME EMAIL PASSWORD; do
    var="SEED_${r}_${f}"
    [ -n "${!var:-}" ] || export "$var=$(read_key "$AHMED/.env" "$var")"
  done
  pw="SEED_${r}_PASSWORD"
  [ "$(printf %s "${!pw}" | wc -c)" -ge 8 ] \
    || fail "$pw is empty or shorter than 8 characters. Set it in school-bus-ahmedservice/.env (8 to 72 characters)."
done
logged ahmed-compose docker compose -f "$COMPOSE" up -d --build --force-recreate || fail "Ahmed's compose did not start (see logs/ahmed-compose.log)"
echo "Waiting for Ahmed's backend to be healthy"
for i in $(seq 1 90); do
  [ "$(docker inspect -f '{{.State.Health.Status}}' school-bus-tracker-api 2>/dev/null)" = "healthy" ] && break
  [ "$(docker inspect -f '{{.State.Running}}' school-bus-tracker-api 2>/dev/null)" = "false" ] && { docker logs school-bus-tracker-api 2>&1 | tail -20; fail "Ahmed's backend stopped"; }
  sleep 2
done
[ "$(docker inspect -f '{{.State.Health.Status}}' school-bus-tracker-api)" = "healthy" ] || fail "Ahmed's backend is not healthy"
echo "Running his provisioning and his seed (again, explicitly; both are safe to rerun)"
logged ahmed-provision docker compose -f "$COMPOSE" exec -T backend sh -c '
  for s in dynamodb sqs cloudwatch iam cache apiGateway ecs; do node scripts/provision.js $s || exit 1; done' \
  || fail "Ahmed's provisioning failed (see logs/ahmed-provision.log)"
logged ahmed-seed docker compose -f "$COMPOSE" exec -T -e SEED_SAMPLE_DATA=true backend node scripts/seed.js \
  || fail "Ahmed's seed failed (see logs/ahmed-seed.log)"
AHMED_ID=$(aws apigateway get-rest-apis --query "items[?name=='school-bus-tracker-api'].id | [0]" --output text)
[ -n "$AHMED_ID" ] && [ "$AHMED_ID" != "None" ] || fail "Ahmed's API Gateway was not found"
AHMED_BASE="/restapis/$AHMED_ID/local/_user_request_"
AHMED_URL="http://localhost:4566$AHMED_BASE"
echo "Ahmed's API: $AHMED_URL"

# ---------------------------------------------------------------------------
step "3a. Ali: bash infra/deploy.sh"
[ -d "$ALI/node_modules" ] || (cd "$ALI" && logged ali-install npm ci) || fail "npm ci failed in Ali's repo"
(cd "$ALI" && logged ali-deploy bash infra/deploy.sh) || fail "Ali's deploy failed (see logs/ali-deploy.log)"
ALI_URL=$(read_key "$ALI/out/api-url.txt" API_URL)
echo "Ali's API: $ALI_URL"

step "3b. Yehia: bash infra/deploy.sh"
[ -d "$YEHIA/node_modules" ] || (cd "$YEHIA" && logged yehia-install npm ci) || fail "npm ci failed in Yehia's repo"
(cd "$YEHIA" && logged yehia-deploy bash infra/deploy.sh) || fail "Yehia's deploy failed (see logs/yehia-deploy.log)"
YEHIA_ID=$(aws apigatewayv2 get-apis --query "Items[?Name=='route-stop-http-api'].ApiId | [0]" --output text)
YEHIA_URL="http://$YEHIA_ID.execute-api.localhost.floci.io:4566"
echo "Yehia's API: $YEHIA_URL"

# ---------------------------------------------------------------------------
step "4. Seed scripts (Ali, then Yehia)"
(cd "$ALI" && logged ali-seed node scripts/seed-floci.js && logged ali-sessions node scripts/make-test-sessions.js) \
  || fail "Ali's seed failed"
(cd "$YEHIA" && logged yehia-seed node scripts/seed-floci.js && logged yehia-sessions node scripts/make-test-sessions.js) \
  || fail "Yehia's seed failed"
# Ali's script rewrites test-tokens.txt. Add Yehia's tokens (his script writes them
# inside his repo) and the demo accounts, then delete his copy.
if [ -f "$YEHIA/.test-tokens.local" ]; then
  sed -n 's/^\([A-Z0-9_]*\)=/YEHIA_\1=/p' "$YEHIA/.test-tokens.local" >> "$TOKENS"
  rm -f "$YEHIA/.test-tokens.local"
fi
{
  echo
  echo "# Demo accounts (Ahmed's seed). Passwords: the SEED_*_PASSWORD values you set."
  for r in ADMIN SUPERVISOR PARENT; do v="SEED_${r}_EMAIL"; echo "DEMO_${r}_EMAIL=${!v}"; done
} >> "$TOKENS"
echo "Test tokens saved in $TOKENS (not printed)"
echo "Log in on the frontend as: $SEED_ADMIN_EMAIL (admin), $SEED_SUPERVISOR_EMAIL (supervisor), $SEED_PARENT_EMAIL (parent)"

# ---------------------------------------------------------------------------
step "5. Holidays: delete Ahmed's sample holidays (holiday-eg-*), load the real ones"
IDS=$(aws dynamodb scan --table-name Holidays --projection-expression id \
  --query "Items[?starts_with(id.S, 'holiday-eg-')].id.S" --output text)
for id in $IDS; do
  [ "$id" = "None" ] && continue
  aws dynamodb delete-item --table-name Holidays --key "{\"id\":{\"S\":\"$id\"}}"
  echo "deleted $id"
done
PARENT1=$(read_key "$TOKENS" PARENT1_TOKEN)
HOL=$(curl -s --max-time 60 -H "Authorization: Bearer $PARENT1" "$ALI_URL/api/holidays")
PARENT1=
echo "$HOL" | node -e "
  let s=''; process.stdin.on('data',d=>s+=d).on('end',()=>{
    try { const j=JSON.parse(s); const list=Array.isArray(j)?j:(j.holidays||j.items||j.data||[]);
      console.log('GET /api/holidays: '+list.length+' holidays'+(list[0]?' (first: '+(list[0].name||'')+' '+(list[0].date||'')+')':''));
      if(!list.length) console.log('WARNING: no holidays came back');
    } catch { console.log('WARNING: holidays answer was not JSON: '+s.slice(0,120)); } });"

# ---------------------------------------------------------------------------
step "6. TripStops for $TRIP"
count_stops() {
  aws dynamodb query --table-name TripStops --key-condition-expression "trip_id = :t" \
    --expression-attribute-values "{\":t\":{\"S\":\"$TRIP\"}}" \
    --query "length(Items[?arrive_from && arrive_to])" --output text 2>/dev/null || echo 0
}
N=$(count_stops)
if [ "$N" -gt 0 ] 2>/dev/null; then
  echo "OK: Yehia's seed made $N TripStops rows for $TRIP"
else
  echo "NOT OK: $TRIP has no TripStops rows. Yehia's seed makes the trips but no stop times."
fi
# Demo times, relative to now, so a next bus always shows during the recording:
# morning runs start 30 minutes from now, afternoon runs 3 hours from now,
# one 10-minute window per stop. Set as the admin through Ahmed's API
# (PUT /api/trips/:id/times): data only, no code.
echo "Setting demo stop times relative to now ($(date +%H:%M)) through Ahmed's API"
ADMIN_TOKEN=$(node -e "
  const [url,email,pw]=process.argv.slice(1);
  fetch(url+'/api/sessions',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify({email,password:pw})})
    .then(r=>r.json()).then(j=>process.stdout.write(j.token||'')).catch(()=>{});"   "$AHMED_URL" "$SEED_ADMIN_EMAIL" "$SEED_ADMIN_PASSWORD")
[ -n "$ADMIN_TOKEN" ] || echo "WARNING: admin login on Ahmed's API failed; times not set"
for ROUTE in maadi nasr; do
  for RUN in morning:30 afternoon:180; do
    RUN_TYPE=${RUN%%:*}; OFFSET=${RUN##*:}
    T="trip:route-demo-$ROUTE:$RUN_TYPE"
    BODY=$(node -e "
      const [route, offset] = [process.argv[1], Number(process.argv[2])];
      const now = new Date(); const start = now.getHours() * 60 + now.getMinutes() + offset;
      const hhmm = (m) => { m = Math.min(m, 23 * 60 + 59); return String(Math.floor(m / 60)).padStart(2, '0') + ':' + String(m % 60).padStart(2, '0'); };
      if (start + 30 > 24 * 60) console.error('WARNING: ' + route + ' window passes midnight, clamped to 23:59');
      const stops = [1, 2, 3].map((i) => ({ stop_id: 'stop-demo-' + route + '-' + i,
        arrive_from: hhmm(start + (i - 1) * 10), arrive_to: hhmm(start + i * 10) }));
      process.stdout.write(JSON.stringify({ stops }));" "$ROUTE" "$OFFSET")
    CODE=$(curl -s -o "$LOGS/trip-times.json" -w '%{http_code}' -X PUT -H "Authorization: Bearer $ADMIN_TOKEN"       -H 'content-type: application/json' -d "$BODY" "$AHMED_URL/api/trips/$(node -p "encodeURIComponent('$T')")/times")
    echo "  $T: $(node -p "JSON.parse(process.argv[1]).stops.map(s=>s.arrive_from+'-'+s.arrive_to).join(', ')" "$BODY")  -> $CODE"
  done
done
ADMIN_TOKEN=
echo "TripStops rows for $TRIP now: $(count_stops)"

# ---------------------------------------------------------------------------
step "7. Health checks"
health() {
  local name=$1 url=$2 code=000
  for i in $(seq 1 10); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 30 "$url") && [ "$code" = "200" ] && break
    sleep 3
  done
  printf '  %-8s %s  %s\n' "$name" "$code" "$url"
}
health Ali   "$ALI_URL/api/health"
health Yehia "$YEHIA_URL/api/health"
health Ahmed "$AHMED_URL/health"
echo
echo "API addresses:"
echo "  Ali   (Favorites & Alerts): $ALI_URL"
echo "  Yehia (Route & Stop):       $YEHIA_URL"
echo "  Ahmed (Schedule, login):    $AHMED_URL"

# ---------------------------------------------------------------------------
step "8. Frontend .env.local"
printf 'VITE_API_GATEWAY_BASE=%s\nVITE_FAVORITES_API_URL=%s\nVITE_ROUTES_API_URL=%s\n' \
  "$AHMED_BASE" "$ALI_URL" "$YEHIA_URL" > "$FRONT/.env.local"
cat "$FRONT/.env.local"

# ---------------------------------------------------------------------------
step "9. Frontend: npm run dev on port 5173"
[ -d "$FRONT/node_modules" ] || (cd "$FRONT" && logged front-install npm ci) || fail "npm ci failed in the frontend"
if command -v powershell.exe >/dev/null 2>&1; then
  # Windows (Git Bash): stop any old Vite, then start it detached from this
  # shell, so it keeps running after the script ends.
  for pid in $(netstat -ano | grep -E '[:.]517[0-9] .*LISTENING' | awk '{print $NF}' | sort -u); do
    echo "stopping old Vite (PID $pid)"; taskkill /PID "$pid" /T /F >/dev/null 2>&1
  done
  WIN_FRONT=$(cygpath -w "$FRONT"); WIN_LOG=$(cygpath -w "$LOGS/vite.log")
  powershell.exe -NoProfile -Command "Start-Process -WindowStyle Hidden -FilePath cmd.exe -WorkingDirectory '$WIN_FRONT' -ArgumentList '/c','npm run dev -- --strictPort > \"$WIN_LOG\" 2>&1'"
else
  # macOS / Linux
  for pid in $(lsof -ti tcp:5173 2>/dev/null); do echo "stopping old Vite (PID $pid)"; kill "$pid"; done
  (cd "$FRONT" && nohup npm run dev -- --strictPort > "$LOGS/vite.log" 2>&1 &)
fi
for i in $(seq 1 30); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:5173/)" = "200" ] && break; sleep 1
done
printf '  %-8s %s  %s\n' Vite "$(curl -s -o /dev/null -w '%{http_code}' http://localhost:5173/)" http://localhost:5173/

echo
echo "Ready. Open http://localhost:5173/"
