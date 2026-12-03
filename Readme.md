# DBILDUNGS-IAM-KEYCLOAK-PROVIDERS

This repository is designed for creating custom **providers** for our **dbildungs-iam-keycloak** instance. It serves as the foundation for extending Keycloak's functionality to meet our specific requirements, such as custom protocol mappers, event listeners, and other extensions.

## Mapper failure handling

Backend HTTP errors (all non-2xx responses), connection failures and response processing exceptions abort mapping. Both mappers throw the shared `com.spsh.util.TokenInterceptorException` and retain the original cause. The error message identifies the affected protocol: `Failed to fetch or process SPSH API data for OIDC token` or `Failed to fetch or process SPSH API data for SAML assertion`. `TokenInterceptorException` is a custom runtime exception.

Behavior covered by the mapper tests:

- OIDC: `TokenManager.createClientAccessToken` propagates mapper exceptions. `AccessTokenResponseBuilder.generateAccessToken()` therefore aborts before the response is built or the token is signed.
- SAML: `SamlProtocol.authenticated` catches the mapper exception and returns `ErrorPage.error` with `BAD_REQUEST` instead of building the authenticated SAML response.
- `ignoreMissingPath=true` still allows an absent optional JSON path in a successful OIDC response; it does not suppress backend errors. Existing handling of missing mapper configuration is unchanged.
- SAML also supports `ignoreMissingPath=true` for optional V2 fields. JSON arrays are mapped to separate SAML `AttributeValue` elements.

## Running Tests

Run tests from the repository root. These commands do not create a provider JAR:

```bash
mvn test
mvn -Dtest=SpshApiOidcMapperTest test
mvn -Dtest=SpshApiSamlMapperTest test
```

With JDK 26, append `-DargLine=-Dnet.bytebuddy.experimental=true` to any of the commands above, for example:

```bash
mvn test -DargLine=-Dnet.bytebuddy.experimental=true
```

Test reports are written to `target/surefire-reports/`.

The scripts in `scripts/` have dependency-free Python tests with local stubs:

```bash
python3 -B -m unittest discover -s scripts -p 'test_*.py' -v
```

## Integration Tests

[`scripts/integration-test.sh`](./scripts/integration-test.sh) tests the mappers in a real `dbildungs-iam-keycloak` image. It starts Keycloak with the SPSH dev realm and a stub of the SPSH backend ([`scripts/spsh-api-stub.py`](./scripts/spsh-api-stub.py)) in Docker, creates a test user and uses `verify-oidc-token.sh` and `verify-saml-token.sh` to check that:

- all OIDC claims and SAML attributes contain the stubbed backend data,
- the mappers send the API key, `sub`, `keycloakClientId` and `includeEmailAddress` to the backend,
- a backend error aborts OIDC token and SAML assertion issuance.

Requires Docker, `curl`, `jq`, `openssl` and Python 3. Run it from this repository's root, with `dbildungs-iam-keycloak` checked out next to it:

```bash
mvn clean package
mkdir -p target/spsh-providers && cp target/keycloak-providers-*-SNAPSHOT.jar target/spsh-providers/keycloak-providers.jar
docker build --target development --build-context spsh-providers=target/spsh-providers \
  -t spsh-keycloak-itest:local ../dbildungs-iam-keycloak
KEYCLOAK_IMAGE=spsh-keycloak-itest:local \
  REALM_FILE=../dbildungs-iam-keycloak/charts/dbildungs-iam-keycloak/dev-realm-spsh.json \
  PROVIDER_JAR=target/spsh-providers/keycloak-providers.jar \
  ./scripts/integration-test.sh
```

`--build-context spsh-providers=<dir>` replaces the provider release pinned in the `dbildungs-iam-keycloak` Dockerfile with `<dir>/keycloak-providers.jar`. Set `KEYCLOAK_PORT` if port 8080 is in use and `KEEP_CONTAINERS=1` to inspect the containers afterwards.

CI ([`provider-tests.yml`](./.github/workflows/provider-tests.yml)) runs the unit tests, the script tests and the integration test for pull requests and pushes to `main`. Other branches can be tested via *Run workflow* (`workflow_dispatch`). The integration job also fails if `keycloak.version` in `pom.xml` differs from the Keycloak version of the `dbildungs-iam-keycloak` Dockerfile. `dbildungs-iam-keycloak` runs the same integration test against its own image before publishing it.

## Building the Provider

Always use the Keycloak version from the [dbildungs-iam-keycloak Dockerfile on GitHub](https://github.com/dbildungsplattform/dbildungs-iam-keycloak/blob/main/Dockerfile) as the source of truth. Keep `keycloak.version` in `pom.xml` aligned with that image's Keycloak product version before building or testing. An image revision suffix is not part of the Keycloak product version and must not be included in the Maven dependency version. CI enforces this; check it locally with:

```bash
./scripts/check-keycloak-version.sh ../dbildungs-iam-keycloak/Dockerfile
```

Build the provider JAR from the repository root:

```bash
mvn clean package
```

The bundled JAR is written to `target/keycloak-providers-0.0.0-SNAPSHOT.jar`. Local builds are always snapshots; release versions are set from the Git tag (see [Releasing](#releasing)).

To also run the Maven verification phase, use:

```bash
mvn clean verify
```

Both build commands execute tests by default. The JDK 26 compatibility argument also applies to builds:

```bash
mvn clean package -DargLine=-Dnet.bytebuddy.experimental=true
```

## Local Setup

Prerequisite: [Maven](https://maven.apache.org/) (e.g. via `brew install maven`) and Docker.

To test local changes to the providers in a Keycloak instance started via `dbildungs-iam-server/compose.yaml`:

1. Build the provider JAR (see [Building the Provider](#building-the-provider) for the JDK 26 compatibility argument):
    ```bash
    mvn clean package
    ```
    Result: `target/keycloak-providers-0.0.0-SNAPSHOT.jar` (already bundled as a fat JAR with all dependencies via the `maven-shade-plugin`).

2. Rebuild the local dev image of `dbildungs-iam-keycloak` with this JAR instead of the pinned provider release:
    ```bash
    cd ../dbildungs-iam-keycloak
    ./build-dev.sh ../dbildungs-iam-keycloak-providers/target/keycloak-providers-0.0.0-SNAPSHOT.jar
    ```
    This tags the image as `ghcr.io/dbildungsplattform/dbildungs-iam-keycloak:latest` — the same name referenced by `dbildungs-iam-server/compose.yaml`. Docker Compose won't pull again as long as an image with this tag already exists locally.

3. Recreate the Keycloak container in `dbildungs-iam-server` (a plain restart is not enough, the container must be recreated to actually use the new image):
    ```bash
    cd ../dbildungs-iam-server
    docker compose rm -sf keycloak
    docker compose --profile third-party up -d keycloak
    ```
    > Note: this wipes all Keycloak users (Keycloak's `dev-file` storage isn't persisted outside the container), so the `dbildungs-iam-server` DB ends up out of sync with it. If logins subsequently fail with `invalid_grant`, see the [troubleshooting note](#troubleshooting-invalid_grant--invalid-user-credentials) below.

The admin console is then available at [http://localhost:8080/admin/master/console/](http://localhost:8080/admin/master/console/) (login `admin`/`admin`).

To verify the providers, use the `vidis-test` OIDC client or the `saml-test` SAML client. Both have six V2 API mappers (`rolle`, `schulkennung`, `vorname`, `email`, `nachname`, `uid`), configured in the [development realm](../dbildungs-iam-keycloak/charts/dbildungs-iam-keycloak/dev-realm-spsh.json). Each mapper uses the current session's client ID and requests email data. The development `Lehrkraft` role grants access to both clients; `hschuster` is a seeded user with that role.

## Releasing

Provider JARs are never committed to `dbildungs-iam-keycloak`. Every change is released with its own SemVer version:

1. Merge your change into `main` here. CI must be green.
2. Tag the merge commit with the next version and push the tag:
    ```bash
    git tag v1.9.0 && git push origin v1.9.0
    ```
3. [`release.yml`](./.github/workflows/release.yml) then:
    - runs the unit, script and integration tests with version `1.9.0`,
    - publishes a [GitHub Release](https://github.com/dbildungsplattform/dbildungs-iam-keycloak-providers/releases) with the tested `keycloak-providers-1.9.0.jar` and `keycloak-providers-1.9.0.jar.sha256`,
    - opens a pull request in `dbildungs-iam-keycloak` that pins the release (`PROVIDERS_VERSION` and `PROVIDERS_SHA256` in its `Dockerfile`).
4. Review that pull request. Its pipeline builds the image, runs the integration test and deploys a review namespace. After merging, release `dbildungs-iam-keycloak` as usual by pushing a SemVer tag there.

Required configuration in this repository:

- Secret `KEYCLOAK_REPO_TOKEN`: fine-grained token with *Contents* and *Pull requests* write access on `dbildungs-iam-keycloak`. The default `GITHUB_TOKEN` cannot push there, and its pushes would not trigger the `dbildungs-iam-keycloak` pipeline.
- Optional variable `KEYCLOAK_REPO_REF` (default `main`): the `dbildungs-iam-keycloak` branch that tests use and that release pull requests target.

`build-dev.sh` (`--target development`) is only ever used for your local Docker container — it is never invoked by CI.

## Verifying a token via curl (local & dev/feature deployment)

The `vidis-test` client has `directAccessGrantsEnabled: false` by default, so it doesn't support the OAuth2 password grant out of the box. To still pull a real access token via curl (e.g. to check whether the custom claims from the providers actually show up), temporarily flip that setting through the Admin REST API, request a token, then revert it. This works the same way locally and against a dev/feature deployment — only `KEYCLOAK_URL` and the admin credentials differ (see the internal deployment docs for the actual dev/feature Keycloak URL).

A ready-to-use script that automates all of the steps below (plus sanity checks and error handling) is checked in at [`scripts/verify-oidc-token.sh`](./scripts/verify-oidc-token.sh):

```bash
./scripts/verify-oidc-token.sh
```

It picks up `KEYCLOAK_URL`, `REALM`, `CLIENT_ID`, `ADMIN_USER`, `ADMIN_PASSWORD`, `TEST_USERNAME` and `TEST_PASSWORD` from your shell environment if already exported, and otherwise falls back to the same local-dev defaults used below — so it works unchanged for a dev/feature deployment too, e.g.:

```bash
KEYCLOAK_URL="https://<namespace>-keycloak.<dev-domain>" ADMIN_PASSWORD="<from 1Password>" ./scripts/verify-oidc-token.sh
```

The manual, step-by-step version of what the script does:

```bash
KEYCLOAK_URL="http://localhost:8080"     # dev/feature: use the Keycloak URL of that environment
REALM="SPSH"
ADMIN_USER="admin"
ADMIN_PASSWORD="admin"                    # local; for dev/feature take this from the cluster's 1Password vault
TEST_USERNAME="hschuster"                 # seeded Lehrkraft with access to vidis-test (OIDC) and saml-test (SAML) clients
TEST_PASSWORD=<PW>

# 1. Get an admin token (master realm, admin-cli allows the password grant)
ADMIN_TOKEN=$(curl -s -X POST "$KEYCLOAK_URL/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli \
  -d username="$ADMIN_USER" -d password="$ADMIN_PASSWORD" \
  | jq -r .access_token)

# 2. Look up the vidis-test client UUID and temporarily enable the password grant
CLIENT_UUID=$(curl -s "$KEYCLOAK_URL/admin/realms/$REALM/clients?clientId=vidis-test" \
  -H "Authorization: Bearer $ADMIN_TOKEN" | jq -r '.[0].id')

curl -s -X PUT "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_UUID" \
  -H "Authorization: Bearer $ADMIN_TOKEN" -H 'Content-Type: application/json' \
  -d "$(curl -s "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_UUID" \
        -H "Authorization: Bearer $ADMIN_TOKEN" | jq '.directAccessGrantsEnabled=true')"

# 3. Get the token for a real user via vidis-test (secret fetched via API, never hardcoded)
VIDIS_SECRET=$(curl -s "$KEYCLOAK_URL/admin/realms/$REALM/clients/$CLIENT_UUID/client-secret" \
  -H "Authorization: Bearer $ADMIN_TOKEN" | jq -r .value)

TOKEN=$(curl -s -X POST "$KEYCLOAK_URL/realms/$REALM/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=vidis-test -d client_secret="$VIDIS_SECRET" \
  -d username="$TEST_USERNAME" -d password="$TEST_PASSWORD" \
  | jq -r .access_token)

# 4. Inspect the claims in the access token (rolle, schulkennung, vorname, email, nachname, uid)
echo "$TOKEN" | cut -d. -f2 | base64 -d 2>/dev/null | jq
```

Afterwards, repeat step 2 with `directAccessGrantsEnabled=false` to restore the client's original configuration.

## Verifying a SAML assertion (local & dev/feature deployment)

[`scripts/verify-saml-token.sh`](./scripts/verify-saml-token.sh) tests the V2 SAML mappers for `saml-test` and prints the attributes as JSON. Requires `curl`, Python 3, the deployed provider and a configured test client with seeded access (`Lehrkraft`). No admin credentials are needed.

Run from this repository's root:

```bash
./scripts/verify-saml-token.sh

./scripts/verify-saml-token.sh \
  --keycloak-url "https://<namespace>-keycloak.<dev-domain>" \
  --test-username hschuster
```

Override the password with `TEST_PASSWORD` or `--test-password`. CLI flags override environment variables and defaults; `--help` lists all options.

The script checks assertion issuance and mapped values, not XML signatures.

#### Finding `directAccessGrantsEnabled` in the Admin UI

If you prefer to toggle it manually in the Admin Console instead of via curl (step 2 below):

1. Select the **SPSH** realm (top left)
2. **Clients** → click on the `vidis-test` client
3. **Settings** tab → **Capability config** section
4. Toggle **"Direct access grants"** — this is `directAccessGrantsEnabled` in the JSON/REST API. Don't forget **Save**, and switch it back off after testing.

#### Troubleshooting: `invalid_grant` / "Invalid user credentials"

Recreating the local Keycloak container (`docker compose rm -sf keycloak && docker compose --profile third-party up -d keycloak`) wipes all users, since Keycloak's `dev-file` storage isn't persisted outside the container. The `dbildungs-iam-server` Postgres DB, however, still has the old person data — so it's now out of sync with the fresh Keycloak instance, and logins fail with `invalid_grant`.

Simply re-seeding on top of that DB doesn't work either (existing rows conflict with the seed data — `DbSeedConsole` even refuses with "Seeding data has already been created in database!"). Removing just the `db` container isn't enough either, since its data lives in the named `db-data` Docker volume, which survives container recreation — `docker compose rm/down -v` only removes *anonymous* volumes, not named ones, and `docker compose down` can't be scoped to a single service anyway (it would also wipe the mariadb/kafka volumes). So the named volume has to be removed explicitly, then the full setup re-run so persons/Keycloak-users are recreated in sync:

```bash
cd ../dbildungs-iam-server
docker compose rm -sf db && docker volume rm dbildungs-iam-server_db-data
docker compose up -d db
npm run setup   # db:migration-apply + keycloak:update-clients + db:seed dev
```



