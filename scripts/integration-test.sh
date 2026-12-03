#!/usr/bin/env bash
#
# Integration test for the SPSH OIDC and SAML mappers against a real dbildungs-iam-keycloak image.
#
# Starts the SPSH API stub (scripts/spsh-api-stub.py) and Keycloak with the SPSH dev realm in Docker,
# creates a test user and verifies via verify-oidc-token.sh / verify-saml-token.sh that:
#   - all mapped claims/attributes contain the stubbed backend data,
#   - the mappers send the expected request (api-key, sub, keycloakClientId, includeEmailAddress),
#   - a backend error aborts OIDC token and SAML assertion issuance.
#
# Usage:
#   KEYCLOAK_IMAGE=<image> REALM_FILE=<dev-realm-spsh.json> [PROVIDER_JAR=<jar>] ./scripts/integration-test.sh
#
#   KEYCLOAK_IMAGE  dbildungs-iam-keycloak image to test (e.g. built with --target development).
#   REALM_FILE      dbildungs-iam-keycloak charts/dbildungs-iam-keycloak/dev-realm-spsh.json.
#   PROVIDER_JAR    optional; fails if the image does not contain exactly this provider JAR.
#   KEYCLOAK_PORT   host port for Keycloak (default 8080).
#   KEEP_CONTAINERS set to 1 to keep the containers for debugging.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
: "${KEYCLOAK_IMAGE:?KEYCLOAK_IMAGE is required}"
: "${REALM_FILE:?REALM_FILE is required}"
: "${PROVIDER_JAR:=}"
: "${KEYCLOAK_PORT:=8080}"
: "${KEEP_CONTAINERS:=0}"
: "${STUB_IMAGE:=python:3.13-alpine}"

PROVIDER_PATH=/opt/keycloak/providers/keycloak-providers.jar
API_KEY="integration-test-api-key"
REALM=SPSH
TEST_USERNAME="itest-lehrkraft"
TEST_PASSWORD="ITest-Passw0rd!"
SUFFIX="spsh-itest-$$"
NETWORK="$SUFFIX"
STUB_CONTAINER="$SUFFIX-api-stub"
KEYCLOAK_CONTAINER="$SUFFIX-keycloak"
KEYCLOAK_URL="http://localhost:$KEYCLOAK_PORT"

log() { printf '\n==> %s\n' "$1" >&2; }
die() { printf 'FAILED: %s\n' "$1" >&2; exit 1; }

for binary in docker curl jq python3 openssl; do
    command -v "$binary" >/dev/null 2>&1 || die "'$binary' is required but not installed."
done
[[ -f "$REALM_FILE" ]] || die "REALM_FILE '$REALM_FILE' not found."
REALM_FILE="$(cd -- "$(dirname -- "$REALM_FILE")" && pwd)/$(basename -- "$REALM_FILE")"

cleanup() {
    local status=$?
    if [[ $status -ne 0 ]]; then
        log "Keycloak logs (last 200 lines)"
        docker logs --tail 200 "$KEYCLOAK_CONTAINER" 2>&1 || true
        log "SPSH API stub logs"
        docker logs --tail 50 "$STUB_CONTAINER" 2>&1 || true
    fi
    if [[ "$KEEP_CONTAINERS" == "1" ]]; then
        log "Keeping containers $KEYCLOAK_CONTAINER and $STUB_CONTAINER (network $NETWORK)"
    else
        docker rm -f "$KEYCLOAK_CONTAINER" "$STUB_CONTAINER" >/dev/null 2>&1 || true
        docker network rm "$NETWORK" >/dev/null 2>&1 || true
    fi
    exit $status
}
trap cleanup EXIT

if [[ -n "$PROVIDER_JAR" ]]; then
    log "Checking that $KEYCLOAK_IMAGE contains $PROVIDER_JAR"
    # sha256sum is not available on macOS by default; python3 is already required.
    expected=$(python3 -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$PROVIDER_JAR")
    actual=$(docker run --rm --entrypoint sha256sum "$KEYCLOAK_IMAGE" "$PROVIDER_PATH" | cut -d' ' -f1) \
        || die "Image does not contain $PROVIDER_PATH."
    [[ "$actual" == "$expected" ]] || die "$PROVIDER_PATH in the image ($actual) is not $PROVIDER_JAR ($expected)."
fi

log "Starting SPSH API stub"
docker network create "$NETWORK" >/dev/null
docker run -d --name "$STUB_CONTAINER" --network "$NETWORK" --network-alias spsh-api-stub \
    -p 127.0.0.1::8000 -e STUB_API_KEY="$API_KEY" \
    -v "$SCRIPT_DIR/spsh-api-stub.py:/stub/spsh-api-stub.py:ro" \
    "$STUB_IMAGE" python3 -u /stub/spsh-api-stub.py >/dev/null
STUB_URL="http://$(docker port "$STUB_CONTAINER" 8000/tcp | head -n 1)"

log "Generating throwaway realm key and certificate"
KEY_DIR=$(mktemp -d)
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=spsh-itest" \
    -keyout "$KEY_DIR/key.pem" -out "$KEY_DIR/cert.pem" 2>/dev/null
pem_body() { grep -v -- '-----' "$1" | tr -d '\n'; }
RSA_KEY=$(pem_body "$KEY_DIR/key.pem")
RSA_CERT=$(pem_body "$KEY_DIR/cert.pem")
rm -rf "$KEY_DIR"

log "Starting Keycloak ($KEYCLOAK_IMAGE)"
docker run -d --name "$KEYCLOAK_CONTAINER" --network "$NETWORK" -p "127.0.0.1:$KEYCLOAK_PORT:8080" \
    -e KC_RS256_PRIVATE_KEY="$RSA_KEY" -e KC_RS256_CERTIFICATE="$RSA_CERT" \
    -e KC_SERVICE_CLIENT_CERTIFICATE="$RSA_CERT" \
    -e KC_SCHOOLSH_CLIENT_SIGNING_CERTIFICATE="$RSA_CERT" -e KC_SCHOOLSH_CLIENT_ENCRYPTION_CERTIFICATE="$RSA_CERT" \
    -e KC_BOOTSTRAP_ADMIN_USERNAME=admin -e KC_BOOTSTRAP_ADMIN_PASSWORD=admin \
    -e INTERNAL_COMMUNICATION_API_KEY="$API_KEY" \
    -e SPSH_BACKEND_SERVER_URL=http://spsh-api-stub:8000 \
    -e KC_ROOT_URL="$KEYCLOAK_URL" \
    -e KC_CLIENT_SECRET=itest-client-secret -e KC_ADMIN_SECRET=itest-admin-secret \
    -e KC_ITSLEARNING_CLIENT_SECRET=itest -e KC_OX_CLIENT_SECRET=itest \
    -e KC_NEXTCLOUD_CLIENT_ID=nextcloud -e KC_NEXTCLOUD_CLIENT_SECRET=itest \
    -e KC_SCHOOLSH_CLIENT_ID=schoolsh -e KC_SCHOOLSH_CLIENT_SECRET=itest \
    -e KC_SCHOOLSH_CLIENT_ROOT_URL=http://localhost:8766 \
    -e PI_BASE_URL=http://localhost:8767 -e PI_REALM=itest -e PI_ADMIN_USER=itest -e PI_ADMIN_PASSWORD=itest \
    -v "$REALM_FILE:/opt/keycloak/data/import/realm-spsh.json:ro" \
    --entrypoint /opt/keycloak/bin/kc.sh "$KEYCLOAK_IMAGE" start-dev --import-realm >/dev/null

log "Waiting for realm $REALM"
for _ in $(seq 1 90); do
    curl -fsS -o /dev/null "$KEYCLOAK_URL/realms/$REALM/.well-known/openid-configuration" 2>/dev/null && break
    [[ "$(docker inspect -f '{{.State.Running}}' "$KEYCLOAK_CONTAINER")" == "true" ]] || die "Keycloak exited during startup."
    sleep 2
done
curl -fsS -o /dev/null "$KEYCLOAK_URL/realms/$REALM/.well-known/openid-configuration" || die "Realm $REALM not available after 180s."

log "Creating test user $TEST_USERNAME"
ADMIN_TOKEN=$(curl -fsS "$KEYCLOAK_URL/realms/master/protocol/openid-connect/token" \
    -d grant_type=password -d client_id=admin-cli -d username=admin -d password=admin | jq -r .access_token)
curl -fsS -o /dev/null -X POST "$KEYCLOAK_URL/admin/realms/$REALM/users" \
    -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
    -d "$(jq -n --arg u "$TEST_USERNAME" --arg p "$TEST_PASSWORD" '{username: $u, enabled: true,
        firstName: "Keycloak", lastName: "User", email: "keycloak.user@example.org", emailVerified: true,
        credentials: [{type: "password", value: $p, temporary: false}]}')"
USER_ID=$(curl -fsS -G "$KEYCLOAK_URL/admin/realms/$REALM/users" -H "Authorization: Bearer $ADMIN_TOKEN" \
    --data-urlencode "username=$TEST_USERNAME" --data-urlencode exact=true | jq -r '.[0].id')
[[ -n "$USER_ID" && "$USER_ID" != "null" ]] || die "Could not create test user."

export KEYCLOAK_URL REALM TEST_USERNAME TEST_PASSWORD ADMIN_USER=admin ADMIN_PASSWORD=admin

log "OIDC: requesting token via vidis-test"
CLAIMS=$(CLIENT_ID=vidis-test "$SCRIPT_DIR/verify-oidc-token.sh") || die "OIDC token request failed."
jq -e --arg uid "$USER_ID" '
    .rolle == "LEHR" and .schulkennung == ["0706054", "0702948"] and .vorname == "Integration"
    and .nachname == "Lehrkraft" and .email == "integration.lehrkraft@schule-sh.example" and .uid == $uid
' <<<"$CLAIMS" >/dev/null || die "Unexpected OIDC claims: $CLAIMS"

log "SAML: requesting assertion via saml-test"
SAML=$(CLIENT_ID=saml-test "$SCRIPT_DIR/verify-saml-token.sh") || die "SAML assertion request failed."
jq -e --arg uid "$USER_ID" '.attributes |
    .rolle == ["LEHR"] and .schulkennung == ["0706054", "0702948"] and .vorname == ["Integration"]
    and .nachname == ["Lehrkraft"] and .email == ["integration.lehrkraft@schule-sh.example"] and .uid == [$uid]
' <<<"$SAML" >/dev/null || die "Unexpected SAML attributes: $SAML"

log "Checking requests received by the SPSH API stub"
REQUESTS=$(curl -fsS "$STUB_URL/_stub/requests")
jq -e --arg sub "$USER_ID" '
    ([.[] | select(.keycloakClientId == "vidis-test")] | length) > 0
    and ([.[] | select(.keycloakClientId == "saml-test")] | length) == 6
    and all(.[]; .sub == $sub and .includeEmailAddress == true
        and (.keycloakClientId == "vidis-test" or .keycloakClientId == "saml-test"))
' <<<"$REQUESTS" >/dev/null || die "Unexpected backend requests: $REQUESTS"

log "Backend failure: token and assertion issuance must be aborted"
curl -fsS -o /dev/null -X PUT "$STUB_URL/_stub/fail-subs" -d "[\"$USER_ID\"]"
if CLIENT_ID=vidis-test "$SCRIPT_DIR/verify-oidc-token.sh" >/dev/null 2>&1; then
    die "OIDC token was issued although the SPSH backend failed."
fi
# verify-saml-token.sh also fails for an assertion without attributes, so inspect the raw response instead.
SAML_ENDPOINT="$KEYCLOAK_URL/realms/$REALM/protocol/saml"
SAML_REQUEST=$(python3 "$SCRIPT_DIR/verify-saml.py" request "$SAML_ENDPOINT" saml-test http://localhost:8765/saml)
SAML_RESULT=$(curl -sS --connect-timeout 10 --max-time 60 -w $'\n%{http_code}' -X POST "$SAML_ENDPOINT" \
    --basic --user "$TEST_USERNAME:$TEST_PASSWORD" -H 'Content-Type: text/xml; charset=utf-8' \
    --data-binary "$SAML_REQUEST") || die "SAML request to $SAML_ENDPOINT failed to execute."
SAML_STATUS="${SAML_RESULT##*$'\n'}"
SAML_BODY="${SAML_RESULT%$'\n'*}"
if grep -Eq '<([[:alnum:]_.-]+:)?(Encrypted)?Assertion[[:space:]/>]' <<<"$SAML_BODY"; then
    die "SAML assertion was issued although the SPSH backend failed: $SAML_BODY"
fi
[[ "$SAML_STATUS" == "400" ]] \
    || die "Expected the SAML mapper to reject the login with HTTP 400, got HTTP $SAML_STATUS: $SAML_BODY"
LOGS=$(docker logs "$KEYCLOAK_CONTAINER" 2>&1)
grep -q 'Failed to fetch or process SPSH API data for OIDC token' <<<"$LOGS" || die "OIDC mapper did not report the backend failure."
grep -q 'Failed to fetch or process SPSH API data for SAML assertion' <<<"$LOGS" || die "SAML mapper did not report the backend failure."

log "All SPSH provider integration tests passed"
