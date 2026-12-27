#!/usr/bin/env bash
# Runs the built backend and frontend images together against a real Postgres,
# registers and logs in a user through the frontend's proxy, then checks both
# shut down cleanly.
#
# usage: smoke-test.sh <backend-image> <frontend-image>
#
# Needs only Docker, with port 8081 free. The containers talk over a private
# network under the host names the frontend's nginx.conf expects, as in
# docker-compose.yml. They are removed on exit, after their logs are printed.
set -euo pipefail

backend="${1:?backend image}"
frontend="${2:?frontend image}"
network=procureflow-smoke
url=http://localhost:8081
email=smoke@example.com
password=smoke-test-password-not-for-production
admin_password="$(head -c 24 /dev/urandom | base64)" # throwaway too
jwt_key="$(head -c 48 /dev/urandom | base64)" # throwaway, new on every run

cleanup() {
  for c in procureflow-smoke-backend procureflow-smoke-frontend; do
    echo "--- $c logs"
    docker logs "$c" 2>&1 || true
  done
  docker rm -fv procureflow-smoke-backend procureflow-smoke-frontend procureflow-smoke-db \
    >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "::error::$1"
  exit 1
}

# wait_for <command...>: retries for up to two minutes.
wait_for() {
  for _ in $(seq 1 60); do
    if "$@" >/dev/null 2>&1; then return 0; fi
    sleep 2
  done
  return 1
}

docker network create "$network" >/dev/null
docker run -d --name procureflow-smoke-db --network "$network" --network-alias postgres \
  -e POSTGRES_DB=procureflow -e POSTGRES_USER=procureflow -e POSTGRES_PASSWORD=procureflow \
  mirror.gcr.io/library/postgres:16-alpine >/dev/null
# -h forces TCP: the image's temporary init server listens on a socket only.
wait_for docker exec procureflow-smoke-db pg_isready -q -h 127.0.0.1 -U procureflow ||
  fail "PostgreSQL never became ready"

# The image's default profile is prod, which has no built-in JWT secret and
# closes the demo accounts. No identity provider is started:
# password login does not need one. The backend applies its migrations itself.
docker run -d --name procureflow-smoke-backend --network "$network" --network-alias backend \
  -e "BOOTSTRAP_ADMIN_PASSWORD=$admin_password" \
  -e DB_URL=jdbc:postgresql://postgres:5432/procureflow \
  -e DB_USERNAME=procureflow \
  -e DB_PASSWORD=procureflow \
  -e "JWT_SECRET=$jwt_key" \
  "$backend" >/dev/null
wait_for docker exec procureflow-smoke-backend \
  wget -qO- http://localhost:8080/actuator/health/readiness ||
  fail "the backend never became ready"

docker run -d --name procureflow-smoke-frontend --network "$network" -p 8081:8080 \
  "$frontend" >/dev/null
wait_for curl -fsS "$url/health" || fail "the frontend never became ready"

# post <path> <json>: prints the body, then the status code on its own line.
post() {
  curl -sS -w '\n%{http_code}' "$url$1" -H 'Content-Type: application/json' --data "$2"
}

response="$(post /api/v1/auth/register \
  "{\"email\":\"$email\",\"password\":\"$password\",\"firstName\":\"Smoke\",\"lastName\":\"Test\"}")"
[ "${response##*$'\n'}" = 201 ] || fail "registration failed: $response"

response="$(post /api/v1/auth/login "{\"email\":\"$email\",\"password\":\"wrong-password\"}")"
[ "${response##*$'\n'}" = 401 ] || fail "a wrong password was not refused: ${response##*$'\n'}"

response="$(post /api/v1/auth/login "{\"email\":\"$email\",\"password\":\"$password\"}")"
[ "${response##*$'\n'}" = 200 ] || fail "login failed: ${response##*$'\n'}"
token="$(jq -r .accessToken <<<"${response%$'\n'*}")"

me="$(curl -fsS -H "Authorization: Bearer $token" "$url/api/v1/users/me")"
[ "$(jq -r .email <<<"$me")" = "$email" ] || fail "the token did not identify the user"
code="$(curl -sS -o /dev/null -w '%{http_code}' "$url/api/v1/users/me")"
[[ "$code" = 40[13] ]] || fail "a request without a token got $code"

login_code() {
  local response
  response="$(post /api/v1/auth/login "{\"email\":\"$1\",\"password\":\"$2\"}")"
  echo "${response##*$'\n'}"
}
for account in admin manager; do
  code="$(login_code "$account@procureflow.test" 'Password123!')"
  [ "$code" = 401 ] || fail "the demo $account account answered $code to the public password"
done
code="$(login_code admin@procureflow.test "$admin_password")"
[ "$code" = 200 ] || fail "the bootstrap admin password got $code"
echo "demo accounts are closed and the bootstrap admin can sign in"

# A route only the Angular app knows must serve its index page.
page="$(curl -fsS "$url/login-page-served-by-the-app")"
grep -qF '<app-root' <<<"$page" || fail "the frontend did not serve the application"
echo "registered and logged in through the frontend"

# expect_exit <container> <code>: stops it with SIGTERM and checks the exit code.
# A container that ignores the signal is killed and exits with 137 instead.
expect_exit() {
  docker stop --time 40 "$1" >/dev/null
  exit_code=$(docker inspect -f '{{.State.ExitCode}}' "$1")
  [ "$exit_code" = "$2" ] || fail "$1 exited with code $exit_code on SIGTERM"
}
expect_exit procureflow-smoke-frontend 0
# The JVM exits with 143 (128 + SIGTERM) after running its shutdown hooks.
expect_exit procureflow-smoke-backend 143
