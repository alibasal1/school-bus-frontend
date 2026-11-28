# school-bus-frontend

School Bus Route Tracker, Team 14 (Lab Group A-2), 26CSCN29H.

The React app (Vite) for School Bus Route Tracker. Authentication and the schedule use the Floci-backed Node.js API in `school-bus-ahmedservice`:

| Repo | Pages | Local access |
|---|---|---|
| `school-bus-ahmedservice` | signup, login, routes, schedule, alerts, favorites APIs | Floci API Gateway, `http://localhost:4566` |

Every API call goes through `src/api.js` and uses the current bearer session:

```
apiRequest('/api/routes')
apiRequest('/api/trips/:id/eta')
```

## Run the whole app

For examiners: these steps run all three backend services and this frontend on
one PC, on one Floci (a local copy of AWS on port 4566). On Windows, use **Git Bash**
for every command.

**1. The 4 repos**

| Repo | What it is |
|---|---|
| https://github.com/alibasal1/school-bus-frontend | this React app, plus `run-whole-app/` |
| https://github.com/alibasal1/school-bus-favorites-alerts | Favorites & Alerts API (Ali) |
| https://github.com/alibasal1/school-bus-route-stop | Route & Stop API (Yehia) |
| https://github.com/ACode00/school-bus-ahmedservice | Schedule & Arrival API, signup and login (Ahmed) |

Install first: Node.js 20 or newer, Docker Desktop (running), Git Bash on Windows,
and the AWS CLI v2. Then make an AWS CLI profile for Floci. Floci accepts these dummy
keys; never use real AWS keys here:

```
aws configure set aws_access_key_id test --profile floci
aws configure set aws_secret_access_key test --profile floci
aws configure set region us-east-1 --profile floci
aws configure set endpoint_url http://localhost:4566 --profile floci
```

**2. Clone all 4 into the same parent folder**, with their default folder names:

```
mkdir school-bus && cd school-bus
git clone https://github.com/alibasal1/school-bus-frontend.git
git clone https://github.com/alibasal1/school-bus-favorites-alerts.git
git clone https://github.com/alibasal1/school-bus-route-stop.git
git clone -c core.autocrlf=false https://github.com/ACode00/school-bus-ahmedservice.git
```

The `-c core.autocrlf=false` matters on Windows: without it Ahmed's `.sh` files get
Windows line endings and his container does not start.

**3. Copy each `.env.example` to `.env` and fill it in.** Every line has a comment.

```
cp school-bus-favorites-alerts/.env.example school-bus-favorites-alerts/.env
cp school-bus-route-stop/.env.example school-bus-route-stop/.env
cp school-bus-ahmedservice/.env.example school-bus-ahmedservice/.env
```

- `school-bus-favorites-alerts/.env`: put a free key from https://calendarific.com in
  `CALENDARIFIC_API_KEY` (for the real Egypt holidays).
- `school-bus-ahmedservice/.env`: set `SEED_ADMIN_PASSWORD`, `SEED_SUPERVISOR_PASSWORD`
  and `SEED_PARENT_PASSWORD` (8 to 72 characters each). See step 6.
- `school-bus-route-stop/.env`: the defaults work.
- This repo needs no `.env`: the script writes `.env.local` with the three API addresses.

**4. Run everything:**

```
cd school-bus-frontend
bash run-whole-app/run-all.sh --fresh
```

It starts Floci if it is not running (with `--fresh` it restarts it, which clears it),
builds and starts Ahmed's backend and worker (`run-whole-app/ahmed-backend.compose.yml`),
runs his provisioning and seed, deploys Ali's and Yehia's services with their
`infra/deploy.sh`, runs their seed scripts, sets the demo trip times (the morning runs
start 30 minutes later, the afternoon runs 3 hours later), checks the three health
addresses, writes `.env.local` and starts Vite. It takes about 10 minutes. Logs:
`run-whole-app/logs/`. Run it without `--fresh` to keep the data that is on Floci.

**5. Open http://localhost:5173**

**6. The admin and supervisor accounts.** Public signup only makes parents. Ahmed's seed
makes one admin, one supervisor and one parent from these lines in
`school-bus-ahmedservice/.env` (the emails have defaults; you choose the passwords):

```
SEED_ADMIN_EMAIL=admin@example.test
SEED_ADMIN_PASSWORD=choose-a-strong-password
SEED_SUPERVISOR_EMAIL=supervisor@example.test
SEED_SUPERVISOR_PASSWORD=choose-a-strong-password
SEED_PARENT_EMAIL=parent@example.test
SEED_PARENT_PASSWORD=choose-a-strong-password
```

`run-all.sh` runs the seed with these values (you can also export them as environment
variables instead). Log in with them on the Login page. Three wrong passwords for one
email block it for 10 minutes.

**7. Git Bash:** put `MSYS_NO_PATHCONV=1` before AWS CLI commands with a path that starts
with `/`, or Git Bash changes the path into a Windows one. For example:

```
MSYS_NO_PATHCONV=1 aws --profile floci logs tail /aws/lambda/favorites-alerts-api --since 15m
```

`run-all.sh` sets it for you.

## Run on your laptop

```
cp .env.example .env.local     (then fill in the three addresses)
npm install
npm run dev                  (site on http://localhost:5173)
```

Run the Floci-backed backend in `school-bus-ahmedservice` and start this Vite app. The frontend runs at `http://localhost:5173`; Vite proxies `/restapis` requests to Floci.

Signup uses name, email, and password. It creates a parent profile in DynamoDB, hashes passwords with bcrypt, and signs the user in with an 8-hour session. Admin and supervisor roles are reserved for operator-provisioned accounts.

`apiRequest` accepts an optional options object:

```
apiRequest('/api/routes', {
  method: 'POST',
  body: { ... },
  headers: { 'Idempotency-Key': '...' },   // optional, merged in
})
```

A 429 is turned into "Too many requests. Try again in N seconds." The thrown
Error also carries `.status`, `.code`, `.details` and `.requestId` for callers
that want them; `.message` reads the same as before, so pages that only show
the message are unaffected.

## Rules

- Shared app entrypoints, API authentication, and API client changes affect all pages.
- Work on a branch, open a pull request, merge after checking it.

## Deploy (Lab 5)

One Vercel project for this repo. Set `VITE_API_GATEWAY_BASE` to the deployed API base path or full API URL.
