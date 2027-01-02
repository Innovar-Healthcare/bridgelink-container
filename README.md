<a name="top"></a>
# Table of Contents

* [Supported tags and respective Dockerfile links](#supported-tags)
* [Supported Architectures](#supported-architectures)
* [Quick Reference](#quick-reference)
* [What is BridgeLink](#what-is-BridgeLink)
* [Hardened (DHI) image](#hardened-dhi-image)
  * [Running WebAdmin alongside](#running-webadmin)
* [Image security scanning](#image-security-scanning)
* [How to use this image](#how-to-use)
  * [Start a BridgeLink instance](#start-bridgelink)
  * [Using `docker stack deploy` or `docker-compose`](#using-docker-compose)
  * [Environment Variables](#environment-variables)
    * [Common mirth.properties options](#common-mirth-properties-options)
    * [Other mirth.properties options](#other-mirth-properties-options)
  * [Using Docker Secrets](#using-docker-secrets)
  * [Security Options](#security-options)
    * [The default admin login, and upgrading to 26.12](#default-admin-login)
  * [Using Volumes](#using-volumes)
    * [The appdata folder](#the-appdata-folder)
    * [Additional extensions](#additional-extensions)
  * [Health checks and readiness](#health-checks)
* [License](#license)

------------

<a name="supported-tags"></a>
# Supported tags and respective Dockerfile links [↑](#top)

BridgeLink 26.6.1 and later run on **Java 21** (the embedded Derby database they ship needs it).
Every earlier release runs on **Java 17** and stays there: a rebuild of an older tag keeps the
JDK it was released with.

For deployments that cannot move to Java 21 yet, 26.9.0 and 26.6.1 are also published on Java 17
— as `<version>-jdk17` (Rocky) and `<version>-dhi-jdk17` (hardened). **Those images require an
external database** — see [Java version](#java-version) before using one.

**Minor-version tags** such as `26.6`, `26.6-dhi` and `26.6-dhi-slim` follow the newest patch of
that release line. Use one to pick up patch releases without also moving to the next minor
release, which `latest` would do. A minor tag follows each release's **primary JDK**, so it can
change Java version within one line: 26.6.0 runs on Java 17 and 26.6.1 on Java 21. If you must
stay on Java 17, use the exact `-jdk17` tags; they have no minor-version tag. When an upgrade has
to be deliberate, pin by digest (see [Tag stability](#tag-stability)).

##### Rockylinux9 OpenJDK 21

* [26.9.0, 26.9, latest](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_26.9.0/)
* [26.6.1, 26.6](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_26.6.1/)

##### Rockylinux9 OpenJDK 17

* [26.9.0-jdk17](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_26.9.0/) — requires an external database ([why](#java-version))
* [26.6.1-jdk17](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_26.6.1/) — requires an external database ([why](#java-version))
* [26.6.0](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_26.6.0/)
* [26.3.1, 26.3](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_26.3.1/)
* [26.3.0](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_26.3.0/)
* [4.6.1](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_4.6.1/Dockerfile)
* [4.6.0](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_4.6.0/Dockerfile)
* [4.5.4](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_4.5.4/Dockerfile)
* [4.5.3](https://github.com/Innovar-Healthcare/bridgelink-container/blob/bl_4.5.3/Dockerfile)

##### Amazon Corretto 21 Debian 13 — Docker Hardened Image (DHI)

* [26.9.0-dhi, 26.9-dhi, latest-dhi](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi)
* [26.9.0-dhi-slim, 26.9-dhi-slim, latest-dhi-slim](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — WebAdmin-only (no bundled Swing Administrator)
* [26.6.1-dhi, 26.6-dhi](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi)
* [26.6.1-dhi-slim, 26.6-dhi-slim](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — WebAdmin-only (no bundled Swing Administrator)

##### Amazon Corretto 17 Debian 13 — Docker Hardened Image (DHI)

* [26.9.0-dhi-jdk17](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — requires an external database ([why](#java-version))
* [26.9.0-dhi-slim-jdk17](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — WebAdmin-only (no bundled Swing Administrator); requires an external database
* [26.6.1-dhi-jdk17](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — requires an external database ([why](#java-version))
* [26.6.1-dhi-slim-jdk17](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — WebAdmin-only (no bundled Swing Administrator); requires an external database
* [26.6.0-dhi](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi)
* [26.6.0-dhi-slim](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — WebAdmin-only (no bundled Swing Administrator)
* [26.3.1-dhi, 26.3-dhi](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi)
* [26.3.1-dhi-slim, 26.3-dhi-slim](https://github.com/Innovar-Healthcare/bridgelink-container/blob/main/Dockerfile.dhi) — WebAdmin-only (no bundled Swing Administrator)

------------

<a name="supported-architectures"></a>
# Supported Architectures [↑](#top)

Docker images for BridgeLink 26.3.0 and later versions support both `linux/amd64` and `linux/arm64` architectures.
```
docker pull --platform linux/arm64 innovarhealthcare/bridgelink:latest
```

------------

<a name="quick-reference"></a>
# Quick Reference [↑](#top)

#### Where to get help:


* [Slack Channel](https://join.slack.com/t/bridgelink01/shared_invite/zt-338scfesm-06MB6s7SggDMc7PIYKs4cw)
* [BridgeLink GitHub](https://github.com/Innovar-Healthcare/BridgeLink/tree/bridgelink_development)
* [BridgeLink Docker GitHub](https://github.com/Innovar-Healthcare/bridgelink-container/tree/main)

#### Where to file issues:

* For issues relating to these Docker images:
  * https://github.com/Innovar-Healthcare/bridgelink-container/issues
* For issues relating to the Connect application itself:
  * https://github.com/Innovar-Healthcare/BridgeLink/issues

------------

<a name="what-is-BridgeLink"></a>
# What is BridgeLink [↑](#top)

BridgeLink is Innovar Healthcare's open-source healthcare integration platform. For more information please visit our [GitHub page](https://github.com/Innovar-Healthcare/BridgeLink/tree/bridgelink_development).

<img src="https://innovar-userdocuments.s3.us-east-2.amazonaws.com/Images/bridgelink-logo.svg" alt="BridgeLink" width="400"/>

------------

<a name="hardened-dhi-image"></a>
# Hardened (DHI) image [↑](#top)

In addition to the default Rocky Linux image (`Dockerfile`), BridgeLink ships a **hardened image**
built on the [Amazon Corretto Debian 13 Docker Hardened Image](https://hub.docker.com/hardened-images/catalog/dhi/amazoncorretto)
(`Dockerfile.dhi`), for environments that require a minimal, near-zero-CVE base. The hardened
runtime has **no shell, no package manager, and runs as non-root UID `65532`**. Its config/startup
logic is handled by a small shell-free Java launcher (`bootstrap/BridgeLinkBootstrap.java`) instead
of the bash `entrypoint.sh` — **all environment variables, Docker secrets, and volumes documented
below work identically on both images.**

Key differences from the Rocky image:

| | Rocky image (`Dockerfile`) | Hardened image (`Dockerfile.dhi`) |
|---|---|---|
| Base | Rocky Linux 9 + OpenJDK 21 (17 for releases before 26.6.1 and the `-jdk17` tags, 25 for the `-jdk25` tags) | Amazon Corretto 21 / Debian 13 DHI (Corretto 17 for releases before 26.6.1 and the `-jdk17` tags, Corretto 25 for the `-jdk25` tags) |
| Non-root UID | 1000 | **65532** |
| Shell / package manager | present | **none** (runtime) |
| Image tag suffix | *(none)* | `-dhi` |

**Published tags.** The hardened image lives in the **same** `innovarhealthcare/bridgelink`
repository — it's just additional tags: `26.9.0-dhi` (version-pinned) and `latest-dhi` (rolling),
sitting alongside the Rocky tags (`26.9.0`, `latest`). You choose the base by tag —
`…/bridgelink:26.9.0` for Rocky, `…/bridgelink:26.9.0-dhi` for hardened. Both are multi-arch
(amd64 + arm64). The two images are the same BridgeLink release and behave identically; only the
base OS/runtime and the non-root UID differ.

A tag may also carry a **JDK qualifier** when one release is published on two Java versions:
`26.9.0-dhi` is the Java 21 build and `26.9.0-dhi-jdk17` the Java 17 one, and from 27.1 a
`-jdk25` tag is the Java 25 build. An unqualified tag always means that release's primary JDK, so
existing references keep pointing where they did.

<a name="tag-stability"></a>
**Tag stability, and what keeps getting patched.** The `-dhi` and `-dhi-slim` tags are **mutable by
design**: when the upstream hardened base is repatched, the same `<version>-dhi` tag is rebuilt and
re-pushed, so pulling a supported version keeps picking up base-image security fixes without you
changing anything. That is deliberate, and it is the reason to pin by **digest** when you need a
reference that cannot move under you:

```bash
docker pull innovarhealthcare/bridgelink@sha256:<digest>
```

The standard Rocky tags work the other way: they are built once per release and are **not** rebuilt,
so OS-level CVEs in them accumulate until the next release.

Minor-version tags move on the same schedule as the tags they follow. `26.6-dhi` moves every week
with the hardened rebuild, and also when a new 26.6 patch ships. The Rocky `26.6` tag moves only
when a new 26.6 patch is published. Either way, a minor tag can move you to a new patch, and with
it a new JDK, without warning. Pin by digest if that is not acceptable.

**Build** (the DHI base is pulled from the free Community registry — run `docker login dhi.io` first).
`BINARY_URL` points at a BridgeLink release tarball:

```
docker build -f Dockerfile.dhi \
  --build-arg BINARY_URL="https://.../BridgeLink_unix_26_9_0.tar.gz" \
  -t innovarhealthcare/bridgelink:26.9.0-dhi .
```

Only if you pull the tarball from a **private `s3://`** bucket (internal Innovar builds), also pass
AWS credentials as a build secret — the build reads it via `aws s3 cp`. It is not needed for a
public `https://` URL:

```
  --build-arg BINARY_URL="s3://your-bucket/BridgeLink_unix_26_9_0.tar.gz" \
  --secret id=aws_credentials,src=$HOME/.aws/credentials
```

<a name="java-version"></a>
**Java version.** Both Dockerfiles default to Java 21, which BridgeLink 26.6.1 and later require.
To build a release from before 26.6.1, pass `--build-arg JAVA_MAJOR=17` — those releases were
published on Java 17, and the weekly `-dhi` rebuild passes the same argument so an older tag keeps
the JDK it shipped with. The acceptance suite checks the runtime's Java version when
`EXPECTED_JAVA` is set (see **Test** below).

**Java 25 builds (`-jdk25` tags).** BridgeLink 27.1 and later also run on Java 25. Those releases
are published on Java 25 beside their Java 21 build, as `<version>-jdk25` (Rocky) and, on the
Corretto 25 hardened base, `<version>-dhi-jdk25` and `<version>-dhi-slim-jdk25`. The unqualified
tags, `latest`, `latest-dhi` and the minor-version tags stay on Java 21; a `-jdk25` tag has no
rolling or minor-version tag, so name the release. The embedded Derby database works on Java 25,
so these images need nothing extra. To build one yourself, pass `--build-arg JAVA_MAJOR=25` with a
27.1 or later release tarball. Earlier releases do not run on Java 25: the Rocky image starts the
server through the release's own launcher, which before 27.1 accepts Java 17 to 21 only and finds
no suitable JVM.

**Java 17 builds (`-jdk17` tags).** For deployments that must stay on Java 17, 26.9.0 and 26.6.1
are also published as `<version>-jdk17` (Rocky) and, on the Corretto 17 hardened base,
`<version>-dhi-jdk17` and `<version>-dhi-slim-jdk17`.

Only the hardened tags are rebuilt weekly against a repatched base. The Rocky image is built once
per release, as it always has been, so its OS packages age until the next release — that is the
same trade the unqualified Rocky tags carry, and it is the reason to prefer a `-dhi` tag if you
want ongoing base patching.

> **These images require an external database.** The Derby database bundled with 26.6.1 and later
> is built for Java 21 and cannot be loaded on 17, so the server refuses to start rather than fail
> later in a way that is harder to diagnose. The image ships the stock default
> (`database = derby`), so a container started with no database configuration logs
>
> ```
> embedded Derby requires Java 21+ as of 26.6.1; upgrade Java or switch to an external database
> ```
>
> and exits with status 1.

This applies to the Rocky `-jdk17` tags exactly as it does to the hardened ones: the
constraint is the bundled Derby, which is the same in both images.

Set `MP_DATABASE` (`postgres`, `mysql`, `oracle` or `sqlserver`) together with `MP_DATABASE_URL`,
`MP_DATABASE_USERNAME` and `MP_DATABASE_PASSWORD` — see [Environment Variables](#environment-variables)
— before starting the container:

```bash
# `db` is your database host — reachable from inside the container, so on a user-defined
# docker network use the service name and attach the container to that network.
docker run -d -p 8443:8443 \
  -e MP_DATABASE=postgres \
  -e MP_DATABASE_URL=jdbc:postgresql://db:5432/bridgelinkdb \
  -e MP_DATABASE_USERNAME=bridgelink -e MP_DATABASE_PASSWORD=... \
  innovarhealthcare/bridgelink:26.9.0-dhi-jdk17
```

`docker-compose.dhi.yml` in this repo is a working two-service example (BridgeLink + Postgres);
point its `image:` at the `-jdk17` tag to use it with this variant.

Nothing else about the image differs from the same release's unqualified `-dhi` tag. Prefer the
Java 21 tags unless a Java 17 runtime is a requirement you cannot change.

**WebAdmin-only (slim) variant.** The new web-based BridgeLink Administrator (WebAdmin) replaces the
legacy Swing desktop client. For deployments that use WebAdmin, the `INCLUDE_ADMIN_CLIENT` build-arg
strips the Swing Administrator from the image:

* `INCLUDE_ADMIN_CLIENT=true` *(default)* — keeps the Swing client. The server serves it via Java
  Web Start, exactly as today.
* `INCLUDE_ADMIN_CLIENT=false` — removes the Swing client jars (`client-lib/`) and the Web Start
  landing page (`public_html/`), producing a smaller, lower-attack-surface image. **The server and
  its REST API are unaffected** — only Java Web Start launching of the Swing client and the `/`
  landing page are dropped (they return `404`). Manage the instance with WebAdmin (its own
  container) or the standalone WebAdmin download instead.

CI publishes this variant for the DHI image as `26.9.0-dhi-slim` / `latest-dhi-slim`, alongside the
full `-dhi` tags. The build-arg works on **both** Dockerfiles; the Rocky slim image is built the same
way (its publish is handled by the Rocky release process):

```
docker build \
  --build-arg BINARY_URL="https://.../BridgeLink_unix_26_9_0.tar.gz" \
  --build-arg INCLUDE_ADMIN_CLIENT=false \
  -t innovarhealthcare/bridgelink:26.9.0-slim .
```

> Note: this image contains BridgeLink **Core** without the Swing client — it does **not** bundle the
> WebAdmin/WebUI itself, which ships as its own separate container.

<a name="running-webadmin"></a>
**Running WebAdmin alongside.** WebAdmin runs as a second container next to BridgeLink
(`innovarhealthcare/bridgelink-webadmin`). Both compose files in this repo and the Helm chart can
start it for you, already pointed at the bundled server. It is off by default:

```
# docker-compose.yml (Rocky) or docker-compose.dhi.yml (hardened) -- then open https://localhost:8444
BL_ACCEPT_LICENSE=1 docker compose --profile webadmin up
BL_ACCEPT_LICENSE=1 docker compose -f docker-compose.dhi.yml --profile webadmin up

# Helm chart. charts/bridgelink/README.md gives the current chart version, how to choose a
# server ID, and how to install from a checkout instead.
helm install bridgelink oci://ghcr.io/innovar-healthcare/charts/bridgelink --version "$CHART_VERSION" \
  --set-string bridgelink.environment.SERVER_ID="$SERVER_ID" \
  --set webadmin.enabled=true --set webadmin.acceptLicense=true
```

WebAdmin is licensed under the Business Source License 1.1 plus the BridgeLink WebAdmin
Supplemental Terms, and neither [`docker-compose.yml`](docker-compose.yml),
[`docker-compose.dhi.yml`](docker-compose.dhi.yml) nor the [chart](charts/bridgelink/) accepts
them for you. `BL_ACCEPT_LICENSE=1` (compose) and `webadmin.acceptLicense=true` (Helm) are how
you do that yourself. Without it, the compose container prints the terms and exits, and the chart
refuses to install WebAdmin.

WebAdmin is not bundled into the BridgeLink images. It is a Node app and BridgeLink is a JVM
server, so one image would need two processes and a supervisor to run them. The hardened image has
no shell to run a supervisor, and adding a Node runtime would add to the CVE surface that image
exists to minimize.

**Run.** The hardened image runs like the Rocky one; you just select it by tag and run as UID
`65532`. Any mounted `appdata` / `custom-extensions` directory must be owned by `65532` so the
container can write to it. A ready-to-use compose file, `docker-compose.dhi.yml`, is the DHI
counterpart of `docker-compose.yml` — pick which one by the `-f` you pass:

```
# Rocky image (default) — uses docker-compose.yml
docker compose up

# Hardened (DHI) image — uses docker-compose.dhi.yml
chown -R 65532:65532 ./appdata
docker compose -f docker-compose.dhi.yml up
```

For Kubernetes, deploy the Helm chart with `--set bridgelink.image.tag=26.9.0-dhi --set bridgelink.runAsUser=65532 --set bridgelink.runAsGroup=65532`.

Behavior notes specific to the hardened image:

* **Graceful shutdown window.** On `docker stop` the launcher forwards the signal to the engine
  and allows up to 110 seconds for queues/DB connections to drain. Docker and Kubernetes still end
  the container at their own limit when that is shorter: 10 seconds by default for Docker, 30 for a
  pod. For queue-heavy deployments give it headroom: `docker stop -t 120`, compose
  `stop_grace_period: 120s`, or a pod `terminationGracePeriodSeconds: 120`. The Helm chart gives a
  cluster's pods that time, after a short wait that lets new connections go to the other pods.

**Test** the images (no-shell [DHI], boot, config/secret/extension injection, Postgres/MySQL, graceful
shutdown, persistence) with the acceptance suite `test/image-test.sh` — the same suite CI runs on PRs:

```
# Hardened (DHI) image — defaults:
BINARY_URL="<release tarball>" test/image-test.sh              # builds, then tests
# Also assert the runtime JDK (CI always does; 17 for releases before 26.6.1, 21 after, 25 for -jdk25):
IMAGE=innovarhealthcare/bridgelink:26.3.1-dhi SKIP_BUILD=1 EXPECTED_JAVA=17 test/image-test.sh
IMAGE=innovarhealthcare/bridgelink:26.9.0-dhi SKIP_BUILD=1 test/image-test.sh   # test an existing image

# Rocky image (UID 1000, shell present -> no-shell check skipped):
BINARY_URL="<release tarball>" IMAGE=innovarhealthcare/bridgelink:26.9.0 \
  DOCKERFILE=Dockerfile EXPECTED_UID=1000 CHECK_NO_SHELL=0 test/image-test.sh

# WebAdmin-only (slim) image — also assert the Swing Administrator was stripped:
IMAGE=innovarhealthcare/bridgelink:26.9.0-dhi-slim SKIP_BUILD=1 \
  EXPECT_NO_ADMIN_CLIENT=1 test/image-test.sh

# A 26.9.0 image built on Java 17: its bundled Derby cannot run there, so point every
# default-backend container at an external database and assert the Derby default is refused:
IMAGE=innovarhealthcare/bridgelink:26.9.0-dhi-jdk17 SKIP_BUILD=1 EXPECTED_JAVA=17 \
  DEFAULT_DB=postgres EXPECT_DERBY_EXIT=1 test/image-test.sh

# A 27.1 or later release on Java 25 (either Dockerfile; Rocky shown):
BINARY_URL="<27.1+ release tarball>" IMAGE=innovarhealthcare/bridgelink:27.1.0-jdk25 \
  DOCKERFILE=Dockerfile EXPECTED_UID=1000 CHECK_NO_SHELL=0 \
  JAVA_MAJOR=25 EXPECTED_JAVA=25 test/image-test.sh
```

In `DEFAULT_DB=postgres` mode the suite starts its own throwaway Postgres and gives each container
its own database on it, so the boot, config-injection, download, healthcheck, shutdown and
persistence checks all still run — only the backend changes.

------------

<a name="image-security-scanning"></a>
# Image security scanning [↑](#top)

Both images are scanned for OS and library vulnerabilities with [Trivy](https://trivy.dev) in CI
(`.github/workflows/build-images.yml`) on every pull request and before publish.

- **Full results** (all severities, OS **and** library, including unfixed) are uploaded as SARIF to the
  repository **Security → Code scanning** tab, one category per image (`trivy-dhi`, `trivy-rocky`).
  Scanning the DHI image makes its near-zero-CVE base claim provable and catches regressions early.
- **Gate:** the build **fails on _fixable_ HIGH/CRITICAL findings in OS / base-image packages**
  (`--ignore-unfixed`, OS packages only) — the layer this repo controls. Unfixed OS CVEs (no upstream
  patch yet) don't fail the build but are still reported.
- **Library / application-JAR CVEs are _not_ gated here.** They come from the BridgeLink release
  tarball baked in via `BINARY_URL`; this repo can't fix them, only a new Core release can. They are
  reported in the SARIF above and tracked against Core separately.

### Scan locally

```
trivy image innovarhealthcare/bridgelink:26.9.0          # Rocky — full report (OS + library)
trivy image innovarhealthcare/bridgelink:26.9.0-dhi      # DHI
# Reproduce the CI gate exactly (OS packages only):
trivy image --severity HIGH,CRITICAL --ignore-unfixed --pkg-types os --exit-code 1 <image>
```

### Triage / allowlist an OS finding

1. Review the finding in the **Security → Code scanning** tab (or the CI job's table output).
2. Fix it by bumping the base image (the Renovate PRs keep the digest-pinned bases current) and letting
   `yum update` / the hardened base pull the patched package.
3. If it must be accepted (false positive, not reachable in our configuration, or awaiting a Rocky/DHI
   erratum), add its CVE ID to [`.trivyignore`](.trivyignore) with a justification and a review date.
   Allowlisted entries are suppressed from the gate, so keep the list short and re-review dated entries.

For a library/app-JAR CVE, raise it against Core rather than here — it is outside the CI gate
scope (the gate scans OS packages only) and stays visible on the Security tab regardless. Once Core
has assessed one as not-exploitable / unfixable, you may also record it in [`.trivyignore`](.trivyignore)
with that justification so local `trivy image` / `--pkg-types library` scans are clean; the CI SARIF
still shows it. (Example already present: Apache Derby `CVE-2022-46337`.)

------------

<a name="how-to-use"></a>
# How to use this image [↑](#top)

<a name="start-bridgelink"></a>
## Start a Bridgelink instance [↑](#top)

Quickly start Bridgelink using embedded Derby database and all configuration defaults. At a minimum you will likely want to use the `-p` option to expose the 8443 port so that you can login with the Administrator GUI or CLI:

```bash
docker run -p 8443:8443 innovarhealthcare/bridgelink
```

You can also use the `--name` option to give your container a unique name, and the `-d` option to detach the container and run it in the background:

```bash
docker run --name mybridgelink -d -p 8443:8443 innovarhealthcare/bridgelink
```

To run a specific version of Connect, specify a tag at the end:

```bash
docker run --name mybridgelink -d -p 8443:8443 innovarhealthcare/bridgelink:26.9.0
```

To run using a specific architecture, specify it using the `--platform` argument:

```bash
docker run --name mybridgelink -d -p 8443:8443 --platform linux/arm64 innovarhealthcare/bridgelink:26.9.0
```

Look at the [Environment Variables](#environment-variables) section for more available configuration options.

------------

<a name="using-docker-compose"></a>
## Using [`docker stack deploy`](https://docs.docker.com/engine/reference/commandline/stack_deploy/) or [`docker-compose`](https://github.com/docker/compose) [↑](#top)

With `docker stack` or `docker-compose` you can easily setup and launch multiple related containers. For example you might want to launch both BridgeLink *and* a PostgreSQL database to run alongside it.

The `docker-compose.yml` and `docker-compose.dhi.yml` files in this repo can also start WebAdmin, the
browser-based administrator, with `--profile webadmin`; see
[Running WebAdmin alongside](#running-webadmin).

```bash
docker-compose -f stack.yml up
```

Here's an example `stack.yml` file you can use:

```yaml
version: "3.1"
services:
  mc:
    image: innovarhealthcare/bridgelink:26.9.0
    platform: linux/amd64
    environment:
        - MP_DATABASE=postgres
        - MP_DATABASE_URL=jdbc:postgresql://db:5432/bridgelinkdb
        - MP_DATABASE_USERNAME=bridgelinktest
        - MP_DATABASE_PASSWORD=bridgelinktest
        - MP_DATABASE_MAX__CONNECTIONS=20
        - MP_DATABASE_CONNECTION_MAXRETRY=2
        - MP_DATABASE_RETRY_WAIT=10000
        - SERVER_ID=xxxxxx-xxxxx-xxxxxx-xxxxxx
        - MP_KEYSTORE_KEYPASS=bridgelinkKeystore
        - MP_KEYSTORE_STOREPASS=bridgelinkKeypass
        - MP_VMOPTIONS=512
    ports:
      - 8080:8080/tcp
      - 8443:8443/tcp
    depends_on:
      - db
  db:
    image: postgres
    environment:
      - POSTGRES_USER=bridgelinktest
      - POSTGRES_PASSWORD=bridgelinktest
      - POSTGRES_DB=bridgelinkdb
    expose:
      - 5432
```



------------

<a name="environment-variables"></a>
## Environment Variables [↑](#top)

You can use environment variables to configure the [mirth.properties](https://github.com/nextgenhealthcare/connect/blob/development/server/conf/mirth.properties) file or to add custom JVM options.

To set environment variables, use the `-e` option for each variable on the command line:

```bash
docker run -e MP_DATABASE='derby' -p 8443:8443 innovarhealthcare/bridgelink
```

You can also use a separate file containing all of your environment variables using the `--env-file` option. For example let's say you create a file **myenvfile.txt**:

```bash
MP_DATABASE=postgres
MP_DATABASE_URL=jdbc:postgresql://<database host>:5432/bridgelinkdb
MP_DATABASE_USERNAME=bridgelinktest
MP_DATABASE_PASSWORD=bridgelinktest
MP_DATABASE_CONNECTION_MAXRETRY=2
MP_DATABASE_RETRY_WAIT=10000
SERVER_ID=xxxxx-xxxxxx-xxxxxx-xxxxx
MP_KEYSTORE_KEYPASS=bridgelinkKeystore
MP_KEYSTORE_STOREPASS=bridgelinkKeypass
MP_VMOPTIONS=512
```

```bash
docker run --env-file=myenvfile.txt -p 8443:8443 innovarhealthcare/bridgelink
```

------------

<a name="common-mirth-properties-options"></a>
### Common mirth.properties options [↑](#top)

<a name="env-database"></a>
#### `MP_DATABASE`

The database type to use for BridgeLink's backend database. Options:

* derby — *not available on the `-jdk17` tags; see [Java version](#java-version)*
* mysql
* postgres
* oracle
* sqlserver

<a name="env-database-url"></a>
#### `MP_DATABASE_URL`

The JDBC URL to use when connecting to the database. For example:
* `jdbc:postgresql://serverip:5432/mirthdb`

MySQL 8 without TLS needs `allowPublicKeyRetrieval=true` in the URL.

<a name="env-database-username"></a>
#### `MP_DATABASE_USERNAME`

The username to use when connecting to the database. If you don't want to use an environment variable to store sensitive information like this, look at the [Using Docker Secrets](#using-docker-secrets) section below.

<a name="env-database-password"></a>
#### `MP_DATABASE_PASSWORD`

The password to use when connecting to the database. If you don't want to use an environment variable to store sensitive information like this, look at the [Using Docker Secrets](#using-docker-secrets) section below.

<a name="env-database-max-connections"></a>
#### `MP_DATABASE_MAX__CONNECTIONS`

The maximum number of connections to use for the internal messaging engine connection pool.

<a name="env-database-max-retry"></a>
#### `MP_DATABASE_CONNECTION_MAXRETRY`

On startup, if a database connection cannot be made for any reason, Connect will wait and attempt again this number of times. By default, will retry 2 times (so 3 total attempts).

<a name="env-database-retry-wait"></a>
#### `MP_DATABASE_RETRY_WAIT`

The amount of time (in milliseconds) to wait between database connection attempts. By default, will wait 10 seconds between attempts.

<a name="env-keystore-storepass"></a>
#### `MP_KEYSTORE_STOREPASS`

The password for the keystore file itself. If you don't want to use an environment variable to store sensitive information like this, look at the [Using Docker Secrets](#using-docker-secrets) section below. If neither keystore password is set, the container generates both on first start and saves them in appdata; see [Keystore passwords](#keystore-passwords).

<a name="env-keystore-keypass"></a>
#### `MP_KEYSTORE_KEYPASS`

The password for the keys within the keystore, including the server certificate and the secret encryption key. If you don't want to use an environment variable to store sensitive information like this, look at the [Using Docker Secrets](#using-docker-secrets) section below.

<a name="env-keystore-type"></a>
#### `MP_KEYSTORE_TYPE`

The type of keystore.


<a name="env-vmoptions"></a>
#### `MP_VMOPTIONS`

A comma-separated list of JVM command-line options to place in the `.vmoptions` file. For example to set the max heap size and HTTPS proxy ports:

* 512,-Dhttp.proxyPort=9001,-Dhttps.proxyHost=9002,-Dhttps.proxyPort=9003


<a name="env-keystore-download"></a>
#### `KEYSTORE_DOWNLOAD`

A URL location of a BridgeLink keystore file. This file will be downloaded into the container and BridgeLink will use it as its keystore.

<a name ="env-extensions-download"></a>
#### `EXTENSIONS_DOWNLOAD`

A URL location of a zip file containing BridgeLink extension zip files. The extensions will be installed on the BridgeLink server.

<a name ="env-custom-jars-download"></a>
#### `CUSTOM_JARS_DOWNLOAD`

A URL location of a zip file containing JAR files, or several separated by commas. The zip is unpacked into `/opt/bridgelink/custom-jars` at every start. That folder is not on any classpath. To use the jars, create a Directory Resource in BridgeLink (Settings > Resources) with the directory `/opt/bridgelink/custom-jars`, then select that resource on the channels that need it. The resource and the channels' choice of it are stored in the database, so this is done once. Only the channels that select the resource load the jars, which keeps one channel's libraries from conflicting with another's.

<a name ="env-custom-properties"></a>
#### `CUSTOM_PROPERTIES`

A URL location of a mirth.properties file. The properties file will replace the /opt/bridgelink/conf/mirth.properties file.
other MP_ variables still can be added into the custom mirth.properties.

<a name ="env-custom-vmoptions"></a>
#### `CUSTOM_VMOPTIONS`

A URL location of a blserver.vmoptions file. The vmoptions file will replace the /opt/bridgelink/blserver.vmoptions.


<a name="env-allow-insecure"></a>
#### `ALLOW_INSECURE`

Allow insecure SSL connections when downloading files during startup. This applies to keystore downloads, plugin downloads, and server library downloads. By default, insecure connections are disabled but you can enable this option by setting `ALLOW_INSECURE=true`.

<a name="env-server-id"></a>
#### `SERVER_ID`

Set the `server.id` to a specific value. Use this to preserve or set the server ID across restarts and deployments. Keep `appdata` as well: it holds the keystore, without which encrypted messages cannot be read. See [Keystore passwords](#keystore-passwords).

------------

<a name="other-mirth-properties-options"></a>
### Other mirth.properties options [↑](#top)

Other options in the mirth.properties file can also be changed. Any environment variable starting with the `MP_` prefix will set the corresponding value in mirth.properties. Replace `.` with a single underscore `_` and `-` with two underscores `__`.

Examples:

* Set the server TLS protocols to only allow TLSv1.2 and 1.3:
  * In the mirth.properties file:
    * `https.server.protocols = TLSv1.3,TLSv1.2`
  * As a Docker environment variable:
    * `MP_HTTPS_SERVER_PROTOCOLS='TLSv1.3,TLSv1.2'`

* Set the max connections for the read-only database connection pool:
  * In the mirth.properties file:
    * `database-readonly.max-connections = 20`
  * As a Docker environment variable:
    * `MP_DATABASE__READONLY_MAX__CONNECTIONS='20'`

------------

<a name="using-docker-secrets"></a>
## Using Docker Secrets [↑](#top)

For sensitive information such as the database/keystore credentials, instead of supplying them as environment variables you can use a [Docker Secret](https://docs.docker.com/engine/swarm/secrets/). There are two secret names this image supports:

##### mirth_properties

If present, any properties in this secret will be merged into the mirth.properties file.

##### blserver_vmoptions

If present, any JVM options in this secret will be appended onto the blserver.vmoptions file.

------------

Secrets are supported with [Docker Swarm](https://docs.docker.com/engine/swarm/secrets/), but you can also use them with [`docker-compose`](#using-docker-compose).

For example let's say you wanted to set `keystore.storepass` and `keystore.keypass` in a secure way. You could create a new file, **secret.properties**:

```bash
keystore.storepass=changeme
keystore.keypass=changeme
```

Then in your YAML docker-compose stack file:

```yaml
version: '3.1'
services:
  mc:
    image: innovarhealthcare/bridgelink
    environment:
      - MP_VMOPTIONS=512
    secrets:
      - mirth_properties
    ports:
      - 8080:8080/tcp
      - 8443:8443/tcp
secrets:
  mirth_properties:
    file: /local/path/to/secret.properties
```

The **secrets** section at the bottom specifies the local file location for each secret.  Change `/local/path/to/secret.properties` to the correct local path and filename.

Inside the configuration for the BridgeLink container there is also a **secrets** section that lists the secrets you want to include for that container.

------------

<a name="security-options"></a>
## Security Options [↑](#top)

### `no-new-privileges`

The `no-new-privileges` flag prevents the container process and any child processes from gaining additional Linux privileges after startup — for example, via `setuid` or `setgid` binaries. This is a defense-in-depth measure: if the application is compromised, an attacker cannot escalate privileges inside the container.

To enable it, add a `security_opt` block to your docker-compose service:

```yaml
services:
  bl:
    image: innovarhealthcare/bridgelink:26.9.0
    security_opt:
      - no-new-privileges:true
```

> **Note:** This option is recommended for production deployments. Verify that all extensions and startup scripts function correctly with this flag enabled before rolling it out, as some tooling that requires privilege escalation during initialization may be affected.

<a name="default-admin-login"></a>
### The default admin login, and upgrading to 26.12

From 26.12.0, the default `admin`/`admin` login on a new server can only read its own user and
change its own password. Every other API call that needs a login answers HTTP 403, over a login
session or Basic authentication, until the password is changed. The setting behind it is
`password.restrictgracesessions = true` in `mirth.properties`, and it applies to any account whose
password does not meet the password requirements or has expired, not only `admin`. Images for
earlier releases are not affected.

Change the password with WebAdmin 26.9.0 or later, the Administrator, or the API: read the user's
`id` from `GET /api/users/current`, then send the new password to `PUT /api/users/{id}/password`
as a `text/plain` body. A 204 means it was accepted; a 200 lists the requirements it did not meet.
The command-line interface cannot change a restricted password.

```bash
curl -k -u admin:admin -H 'X-Requested-With: XMLHttpRequest' -H 'Accept: application/json' \
  https://localhost:8443/api/users/current
curl -k -u admin:admin -H 'X-Requested-With: XMLHttpRequest' -H 'Content-Type: text/plain' \
  -X PUT --data-binary '<new password>' https://localhost:8443/api/users/<id>/password
```

**Upgrading an existing container.** The installers keep a server's existing `mirth.properties`
on upgrade, but this image does not: `conf/` comes from the image, not from a volume. So a
container recreated on a 26.12 image gets `password.restrictgracesessions = true`, even though its
database comes from an earlier release, and every account whose stored password does not meet the
requirements or has expired, automation and integration accounts included, gets 403 until that
password is changed. Since 26.9, a login with such a password raises a "Password does not meet requirements"
server event, which identifies those accounts; one that only uses Basic authentication raises
none, so check those by hand. To keep the earlier behaviour while you change those passwords, set
`MP_PASSWORD_RESTRICTGRACESESSIONS=false`, and remove it once they are done.

------------

<a name="using-volumes"></a>
## Using Volumes [↑](#top)

<a name="the-appdata-folder"></a>
#### The appdata folder [↑](#top)

The application data directory (appdata) stores configuration files and temporary data created by BridgeLink after starting up. This usually includes the keystore file and the `server.id` file that stores your server ID. If you are launching BridgeLink as part of a stack/swarm, it's possible the container filesystem is already being preserved. But if not, you may want to consider mounting a **volume** to preserve the appdata folder.

```bash
docker run -v /local/path/to/appdata:/opt/bridgelink/appdata -p 8443:8443 innovarhealthcare/bridgelink
```

The `-v` option makes a local directory from your filesystem available to the Docker container. Create a folder on your local filesystem, then change the `/local/path/to/appdata` part in the example above to the correct local path.

You can also configure volumes as part of your docker-compose YAML stack file:

```yaml
version: '3.1'
services:
  mc:
    image: innovarhealthcare/bridgelink
    volumes:
      - ~/Documents/appdata:/opt/bridgelink/appdata
```

Both images declare appdata as a volume, so Docker creates one even when you do not mount it.
`docker compose up` reattaches that volume when it recreates a container in place, for example
after you pull a new image, but not after `docker compose down`, and `docker rm` followed by
`docker run` starts with an empty one. Mount a folder or a named volume to keep appdata reliably.

<a name="keystore-passwords"></a>
**Keystore passwords.** The keystore in appdata (`keystore.jks`) is protected by two passwords,
`keystore.storepass` and `keystore.keypass`. If you do not set them, the container generates
random ones on its first start and saves them next to the keystore, in
`appdata/keystore-passwords.properties`. They are applied on every start, so a new container on
the same appdata can still open the keystore. Keep the two files together and back them up
together: the keystore cannot be opened without its passwords.

To choose your own, set [`MP_KEYSTORE_STOREPASS`](#env-keystore-storepass) and
[`MP_KEYSTORE_KEYPASS`](#env-keystore-keypass), or set them through
[Docker Secrets](#using-docker-secrets), before the first start. The container then leaves both
passwords to you and saves no password file. Do not remove or change them later: changing the
setting does not re-encrypt an existing keystore, it only stops it from opening.

Changing the keystore password from the Administrator saves the new passwords inside the container
only. If you do, copy them out (see below) and set them as `MP_KEYSTORE_STOREPASS` and
`MP_KEYSTORE_KEYPASS` before the container is next recreated.

<a name="upgrading-keystore"></a>
**Upgrading from an earlier image.** Earlier images let the server keep its generated keystore
passwords inside the container rather than in appdata, so they were lost whenever the container was
recreated, and the new container started without its web server. If your current container is still
running, copy its settings out **before** you upgrade:

```bash
docker cp <container>:/opt/bridgelink/conf/mirth.properties ./old-mirth.properties
```

Then set `MP_KEYSTORE_STOREPASS` and `MP_KEYSTORE_KEYPASS` to the `keystore.storepass` and
`keystore.keypass` values in that file. The upgraded container opens the existing keystore with them.

If the passwords are already lost, the container stops at startup and its log says the keystore
"exists, but no known password opens it", followed by the same recovery steps. If nothing
encrypted needs to be kept, delete `appdata/keystore.jks` and start again: a new keystore is created
and its passwords are saved. The keystore holds the server's TLS certificate and its
data-encryption key, so anything encrypted with the old key cannot be read afterwards.

------------

<a name="additional-extensions"></a>
#### Additional extensions [↑](#top)

The entrypoint script will automatically look for any ZIP files in the `/opt/bridgelink/custom-extensions` folder and unzip them into the extensions folder before BridgeLink starts up. So to launch BridgeLink with any additional extensions not included in the base application, do this:

```bash
docker run -v /local/path/to/custom-extensions:/opt/bridgelink/custom-extensions -p 8443:8443 innovarhealthcare/bridgelink
```

Create a folder on your local filesystem containing the ZIP files for your additional extensions. Then change the `/local/path/to/custom-extensions` part in the example above to the correct local path.

As with the appdata example, you can also configure this volume as part of your docker-compose YAML file.

------------

<a name="health-checks"></a>
## Health checks and readiness [↑](#top)

Both images declare a `HEALTHCHECK`, so `docker ps` shows a health column and Compose's
`depends_on: {condition: service_healthy}` works without you writing a probe.

```yaml
  my-config-loader:
    depends_on:
      bl:
        condition: service_healthy
        restart: true
```

### What it checks, and why not the port

BridgeLink 27.1 and later answer two health checks, over HTTPS on the same port as the API:

| Address | Answers | Use it for |
|---|---|---|
| `GET /api/health/ready` | `200` with the body `ready`, or `503` with `not ready` | Deciding whether to send this server traffic |
| `GET /api/health/alive` | `200` with the body `alive` while the server can answer requests | Deciding whether to restart it |

Neither needs a sign-in or any header, and neither says anything else about the server.

**Ready** means the server has started, its startup deploy has finished and its main database answers.
It answers within about 2 seconds even when the database hangs, and however long an outage lasts it
never uses more than two threads of its own and one database connection. Each server holds that
connection open from the first time it is asked, so allow for one more per server in your database's
limit. Ready does **not** say that every channel deployed or started, that the database accepts
writes, or that a separate read-only database is up. With embedded Derby it says only that the
database is open.

**Alive** never touches the database.

The image's `HEALTHCHECK` runs in two phases:

| Phase | Address | Passes when |
|---|---|---|
| Until the server is first ready | `/api/health/ready` | HTTP **200** |
| Once it has been ready | `/api/server/version` | HTTP **200** |

So **after the container has once been ready, a database outage does not mark it unhealthy.**
`depends_on: condition: service_healthy` is a startup gate, and restarting BridgeLink does not bring
its database back. Set `BL_HEALTH_ALWAYS_STATUS=true` to keep asking Ready on every check instead: the
container is then unhealthy during an outage and healthy again after it. Under Docker Swarm, which
restarts unhealthy containers, that means a restart during an outage.

#### A load balancer in front of BridgeLink

Point the load balancer's health check at `/api/health/ready`, and give it a timeout of 5 seconds. For
example, in HAProxy:

```
backend bridgelink
    mode tcp
    timeout check 5s
    option httpchk GET /api/health/ready
    http-check expect status 200
    default-server check check-ssl verify none inter 10s fall 3 rise 2
    server bl1 10.0.0.11:8443
    server bl2 10.0.0.12:8443
```

`mode tcp`, which the frontend needs too, passes the encrypted traffic through to BridgeLink.
`verify none` accepts the self-signed certificate BridgeLink starts with; use `ca-file` once you have
installed your own. Servers that share one database all stop being ready when that database is down.

#### BridgeLink versions before 27.1

These do not have the two addresses. The `HEALTHCHECK` notices, because the server answers `404`, and
in the first phase reads `/api/server/status` instead, which passes on status **0**:

| Code | Meaning |
|---|---|
| `0` | OK — database reachable, engine running, startup deploy finished |
| `1` | UNAVAILABLE — database or engine not running |
| `2` | ENGINE_STARTING |
| `3` | INITIAL_DEPLOY — engine up, startup channels still deploying |

On these versions **do not set `BL_HEALTH_ALWAYS_STATUS=true`**. `/api/server/status` holds one server
thread per request for good while the database is unreachable, and a client-side timeout does not
release it, so checking it every 15s strands roughly 240 threads an hour during an outage and
eventually stops the server. The first phase is safe from that in nearly every case, because the
server does not open port 8443 until it has reached the database. The exception is a database that
goes down between the port opening and the server first being ready.

#### Writing your own check

A check against the port or the web root (for example `curl -kf https://localhost:8443`) is **not**
equivalent, and not merely coarser. On the WebAdmin-only image it does not work at all: `public_html`
is stripped, so the web root returns **404** and `curl -kf` never succeeds no matter how ready the
server is. BridgeLink starts its web server *before* the engine and before
the initial channel deploy, so 8443 completes a TLS handshake and serves the web UI while the engine
is still starting. A dependent container gated on a port check can therefore start during exactly
the window in which the API will reject or mis-serve its calls.

On a version before 27.1, three things to know if you check `/api/server/status` yourself:

1. **It always returns HTTP 200**, with the status in the body, even when the server is
   UNAVAILABLE. `curl -f`, and any check that keys on the HTTP status — including a Kubernetes
   `httpGet` probe — passes while the engine is down. You must read the body.
2. **The body is not a bare integer.** It is `<int>0</int>`, or `{"int":0}` if you send
   `Accept: application/json`.
3. **`X-Requested-With` is required** (`server.api.require-requested-with`, default `true`).
   Without it the endpoint returns **HTTP 400**, even though it needs no authentication.

### Tuning and opting out

| Knob | Default | Notes |
|---|---|---|
| `BL_HEALTH_URL` | derived from `https.port` | Point the probe elsewhere (plain HTTP, another port, a context path). The probe then reads that address as `/api/server/status` on every check, so do not pin one of the `/api/health/` addresses, and on any version each check during a database outage then holds a server thread, as described above. Otherwise `https.port` is read from `mirth.properties`, so `MP_HTTPS_PORT` is followed automatically. TLS verification is skipped only for a loopback host; for anything else set `BL_HEALTH_INSECURE=true` if the certificate is self-signed. |
| `BL_HEALTH_ALWAYS_STATUS` | unset | `true` keeps asking whether the server is ready after the first success, so health follows the database. Only for BridgeLink 27.1 or later; see above. |
| `BL_HEALTH_MARKER` | `/tmp/.bridgelink-was-ready` | Where the first-ready marker is written. Container-local by design: a restart re-proves readiness from scratch. |
| `--start-period` | `300s` | Covers a cold boot: database connect-with-retry, schema migration, extension migration and the startup deploy all come before the server is ready. Raise it for a large migration. |
| `--interval` / `--retries` | `15s` / `3` | Once the first check succeeds, three consecutive failures (~45s) mark the container unhealthy. |

To disable it for a service, add `healthcheck: {disable: true}` in Compose, or run with
`docker run --no-healthcheck`.

**If you already run the Rocky image:** it previously declared no healthcheck, so
`condition: service_healthy` needed a `healthcheck:` block of your own and now gates on this one
instead. Plain `docker` never restarts an unhealthy container, but **Docker Swarm does** — if your
first boot can exceed the start period, raise it. **Amazon ECS is unaffected**: it honours only the
`healthCheck` in the task definition and ignores the image's.

### Kubernetes

Kubernetes ignores a Docker `HEALTHCHECK` entirely — the kubelet runs its own probes, from outside
the container. The Helm chart configures all three (see
[`charts/bridgelink/values.yaml`](charts/bridgelink/values.yaml)). A cluster
(`bridgelink.cluster.enabled`) turns all three on. For one pod, **only `livenessProbe` is enabled by
default**:

* **liveness** (on by default) is a cheap `httpGet` against **`/api/server/version`**, not
  `/api/server/status`. Liveness restarts the pod, and a restart does not fix a database outage. It
  needs nothing in the image, so it works against any published tag.
* **startup** and **readiness** (`null` by default for one pod, opt-in) `exec` the same probe the `HEALTHCHECK`
  uses, which asks the right address for the BridgeLink version it runs beside. They are off by
  default because that probe exists only in images built from this repo at or after the change that
  added it, and any chart version can be installed against an older image tag — so a default assuming a newer image would restart-loop those installs.
  `values.yaml` carries the exact block to paste in, and the chart prints a reminder to verify your
  image when you enable them.

What readiness does when the database goes down depends on the setup:

* **In a cluster**, a pod that cannot reach its database leaves the Service, and comes back by itself
  once the database does. It is not restarted. The chart sets `BL_HEALTH_ALWAYS_STATUS=true` for this.
  The pods share one database, so when it is down all of them leave the Service.
* **For one pod** with the same probe turned on, readiness is checked only until the first success, as in
  the `HEALTHCHECK`, and the pod then stays in the Service. Set `BL_HEALTH_ALWAYS_STATUS=true` to
  change that, on BridgeLink 27.1 or later.

On 27.1 and later you can use the two addresses in probes of your own instead: an `httpGet` readiness
probe on `/api/health/ready`, and a liveness probe on `/api/health/alive`, each with `scheme: HTTPS` and
`timeoutSeconds: 5`. Never use Ready for liveness, which would restart the pod in every database outage.

The liveness path is not cosmetic. When the database becomes unreachable, `/api/server/status`
does not return `1` — it **blocks**, because computing the status opens a database connection.
Measured on one server with its database stopped:

| Endpoint | Result with the database down |
|---|---|
| `/api/server/version` | `200` in 73 ms |
| `/api/server/status` | no response in 10 s |

A liveness probe pointed at `/api/server/status` times out and restarts the pod after
`failureThreshold × periodSeconds` of *any* database outage. `/api/server/version` returns an
in-memory value and needs no authentication, so it answers if and only if the JVM and Jetty are
actually serving, which is what liveness should mean.

Three gotchas if you write these yourself: exec probes default to `timeoutSeconds: 1`, which a cold
JVM plus a TLS handshake will exceed; an `httpGet` probe of any address but the two health checks
needs the `X-Requested-With` header or it gets a 400; and any body-parsing check needs its own timeout, or a database outage hangs it
indefinitely. The kubelet does not verify the certificate on an HTTPS probe, so the self-signed
keystore needs no special handling.

------------

<a name="license"></a>
# License [↑](#top)

The Dockerfiles, entrypoint script, Java bootstrap launcher, Helm chart, and any other files used to build these Docker images are Copyright © Innovar Healthcare and licensed under the [Mozilla Public License 2.0](https://www.mozilla.org/en-US/MPL/2.0/) (see [`LICENSE`](LICENSE)).

The hardened image (`Dockerfile.dhi`) is built on the Amazon Corretto Debian 13 Docker Hardened Image; see [`NOTICE`](NOTICE) for third-party attribution and redistribution details (Docker's Apache-2.0 DHI definitions, and the OpenJDK/glibc/Debian package licenses inside the base).
