# AWS Roadmap Troubleshooting Notes

_Last updated: 25 Dec 2026. Progress summary: [PROGRESS.md](PROGRESS.md)._

A running log of every problem hit while working through the [AWS Architect Roadmap](https://claude.ai/artifact/8FqHsGNoNjLg9S5CmrcaLS), from the laptop to AWS. Each entry records the exact symptom, the root cause, the fix, and the lesson behind it, so the same problem takes minutes the second time, and each one becomes a ready interview story (“tell me about a hard bug you fixed”).

The environment: Pop!\_OS (Ubuntu 22.04) laptop, zsh, Docker, Kind and kubectl, JDK 17 as default plus JDK 11 for running the services. The repo is `spring-k8s-cassandra-microservices` (Spring Boot 2.7.14, Spring Cloud 2021.0.9, Cassandra 3.11).

**Issue log**

| # | Phase | Symptom (short) | Root cause | Status |
| --- | --- | --- | --- | --- |
| 1 | 0 · Level 1 | `./mvnw: Permission denied` | Execute bit missing in Git | Fixed, committed (PR #4) |
| 2 | 0 · Level 1 | `GroovyBugError` at startup on Java 17 | Transitive Groovy 2.5.7 can’t run on Java 17 | Worked around (Java 11) |
| 3 | 0 · Level 1 | `NamespaceResolutionFailedException: unresolved namespace` | Spring Cloud Kubernetes expects a cluster | Fixed (env vars in `scripts/local-env.sh`, PR #4) |
| 4 | 0 · Level 1 | `Invalid boolean value 'false --spring...'` | zsh doesn’t word-split `$VAR` | Fixed (env vars) |
| 5 | 0 · Level 1 | `NoSuchMethodError ... ConfigFactory.defaultReferenceUnresolved()` | Cassandra driver pinned to 4.8.0 after the Spring Boot upgrade | Fixed, committed (driver 4.14.1, PR #4) |
| 6 | 0 · Level 1 | Fix applied but same error | Stale jar; `package` without `clean` | Fixed (`clean package`) |
| 7 | 0 · Repo | Claude can read the repo but `git push` returns 403 | Linking GitHub gives read access; writing needs the Claude GitHub App on the repo | Fixed (app installed) |
| 8 | 0 · Repo | `git pull` refuses: local changes would be overwritten | Same edits exist locally (uncommitted) and in the merged PR | Fixed (`git stash -u`, pull, `git stash drop`) |

**Entry format** for new issues: *Symptom* (the exact error line) → *Root cause* → *Fix* (commands) → *Lesson* (the general rule).

## Phase 0, Level 1: services as Java processes

**Result (25 Dec 2026):** all three services healthy; product add (201) and search (200) through the gateway on 8080, `X-Trace-Id` on every response.

**Local test checklist:** passed in full (validation 400, not-found 404, Swagger, orders add/search/projection, Cassandra schema checked with `cqlsh`). **Committed:** the code fixes and the progress doc are in [PR #4](https://github.com/skkrishn1/spring-k8s-cassandra-microservices/pull/4) (`pom.xml`, `scripts/local-env.sh`, `.gitignore`, `mvnw`, `README.md`, `docs/aws-roadmap/PROGRESS.md`). **Still to do in Phase 0:** the three “break it” experiments, then Levels 2 and 3.

### Issue 1: `./mvnw: Permission denied`

- **Symptom:** `./mvnw -DskipTests package` fails with `Permission denied`.
- **Root cause:** the Maven wrapper was committed from Windows without the Unix execute bit, so Linux won’t run it.
- **Fix:**

```bash
chmod +x mvnw
git update-index --chmod=+x mvnw   # records the bit in Git, fixed for every clone
```

- **Lesson:** file permissions are part of what Git stores. Cross-platform repos need executables marked with `git update-index --chmod=+x`, or CI on Linux breaks.

### Issue 2: `GroovyBugError` when starting on Java 17

- **Symptom:** `java.lang.NoClassDefFoundError: Could not initialize class org.codehaus.groovy.vmplugin.v7.Java7` … `Caused by: ... GroovyBugError`, from `GroovyBeanDefinitionReader` during Spring Cloud bootstrap.
- **Root cause:** the jar bundles `groovy-2.5.7-indy.jar`, pulled in by a dependency (not our code). When Groovy is on the classpath, Spring tries to initialise it, and Groovy 2.5 cannot run on Java 17. The project targets Java 11 (`<java.version>11</java.version>`).
- **Fix (now):** run the jars on Java 11; Java 17 is fine for building.

```bash
sudo apt install -y openjdk-11-jdk
export J11=/usr/lib/jvm/java-11-openjdk-amd64/bin/java
$J11 -jar microservice-spring-boot/target/microservice-spring-boot-1.0-SNAPSHOT.jar
```

- **Fix (later, Phase 6):** find the source with `./mvnw -pl microservice-spring-boot dependency:tree -Dincludes=org.codehaus.groovy`, then exclude it or upgrade, and move to Spring Boot 3 / Java 17.
- **Lesson:** a JDK upgrade can break an app through a *transitive* dependency you never chose. Check `dependency:tree` before upgrading the runtime.

### Issue 3: `NamespaceResolutionFailedException: unresolved namespace`

- **Symptom:** startup fails in `KubernetesClientConfigUtils.getApplicationNamespace`.
- **Root cause:** `spring-cloud-starter-kubernetes-client-config` runs during bootstrap and tries to read a Kubernetes ConfigMap for its namespace. Outside a cluster there is no namespace file (`/var/run/secrets/kubernetes.io/serviceaccount/namespace`) and no Kubernetes API, so it aborts. The same happens on EC2 or ECS.
- **Fix:** switch it off with environment variables (Spring maps `SPRING_CLOUD_KUBERNETES_ENABLED` to `spring.cloud.kubernetes.enabled`):

```bash
export SPRING_CLOUD_KUBERNETES_ENABLED=false
export SPRING_CLOUD_KUBERNETES_CONFIG_ENABLED=false
export SPRING_CLOUD_KUBERNETES_SECRETS_ENABLED=false
export SPRING_CLOUD_KUBERNETES_DISCOVERY_ENABLED=false
export SPRING_MAIN_CLOUDPLATFORM=NONE
```

- **Phase 1 follow-up:** add `local` and `aws` Spring profiles so the jar carries this itself.
- **Lesson:** keep platform-specific config behind profiles or environment variables so one jar runs anywhere (twelve-factor: build once, configure per environment).

### Issue 4: `Invalid boolean value 'false --spring.cloud...'`

- **Symptom:** passing the flags as `$NO_K8S` gives one property whose value is the whole string.
- **Root cause:** the terminal is **zsh**. Bash splits an unquoted `$VAR` into words; zsh does not, so all five flags became one argument.
- **Fix:** use environment variables (works in every shell), or `${=NO_K8S}` in zsh.
- **Lesson:** check `echo $SHELL`. Scripts with `#!/bin/bash` run in bash regardless; only typed commands use zsh.

### Issue 5: `NoSuchMethodError: ConfigFactory.defaultReferenceUnresolved()`

- **Symptom:** Spring’s “Correct the classpath” report: `CassandraAutoConfiguration` (from `spring-boot-autoconfigure-2.7.14`) calls a method missing from `config-1.3.4.jar`.
- **Root cause:** the root `pom.xml` pinned `cassandra-java-driver.version` to **4.8.0** (which brings Typesafe Config 1.3.4). Spring Boot was upgraded to 2.7, which expects driver **4.14.1** (Config 1.4.x). A pin in `dependencyManagement` silently overrides the Spring Boot BOM. It affects both data services.
- **Fix:** in the root `pom.xml`:

```bash
sed -i 's|<cassandra-java-driver.version>4.8.0<|<cassandra-java-driver.version>4.14.1<|' pom.xml
sed -i 's|<version>1.4.11</version>|<version>1.5.1</version>|' pom.xml   # native-protocol, needed by 4.14.x
./mvnw clean package -DskipTests
```

- **Verify:** `unzip -l microservice-spring-boot/target/*.jar | grep -E "config-1|java-driver-core"` shows `java-driver-core-4.14.1` and `config-1.4.1`.
- **Lesson:** after a framework upgrade, remove or update every version pin. Let the framework’s BOM pick versions, and comment any pin you keep.

### Issue 6: fix applied, same error

- **Symptom:** pom shows 4.14.1, but the jar still contains `java-driver-core-4.8.0`.
- **Root cause:** the jar wasn’t rebuilt from scratch; `package` without `clean` reused stale output.
- **Fix:** `./mvnw clean package -DskipTests`.
- **Lesson:** after any dependency change, always `clean`, and check the artifact itself rather than the source. CI pipelines build from a clean checkout for exactly this reason.

## Phase 0: Git and GitHub

### Issue 7: Claude can read the repo but can’t push

- **Symptom:** `remote: Claude doesn't have GitHub access to skkrishn1/spring-k8s-cassandra-microservices` … `error: 403` on `git push`.
- **Root cause:** linking a GitHub account to Claude grants read access only. Writing (push, pull requests) needs the **Claude GitHub App** installed on the repository.
- **Fix:** install the app at https://github.com/apps/claude/installations/select_target → account `skkrishn1` → *Only select repositories* → this repo. If it’s already installed, re-link from claude.ai connector settings.
- **Lesson:** least privilege applies to tools too. Grant write access per repository, not to every repo, the same way you’d scope an IAM role.

### Issue 8: `git pull` refuses because local changes would be overwritten

- **Symptom:** after merging PR #4, `git pull` stops with “Your local changes to the following files would be overwritten by merge: pom.xml …” (and complains about untracked `scripts/local-env.sh`).
- **Root cause:** the same fixes exist twice: uncommitted on the laptop and committed in the merged PR. Git won’t overwrite uncommitted work, even if it’s identical.
- **Fix:**

```bash
git stash -u              # set aside local changes, including untracked files
git pull origin master    # bring in the merged PR
git stash drop            # the PR has the same changes; use `git stash pop` instead to keep anything extra
./mvnw clean package -DskipTests && source scripts/local-env.sh && run-all && smoke-test
```

- **Lesson:** commit early from the machine where the work happens, or decide which copy is the source of truth before making the same change in two places.

**Working agreement from here:** changes go on a branch with a pull request, never straight to `master`. At the end of each session, `docs/aws-roadmap/PROGRESS.md` and these notes are updated together.

## How to read a Java or Spring startup failure

Every issue above was solved the same way. Use this order before searching the web:

1. **Find the last `Caused by:`** in the stack trace. The top line is often a wrapper; the deepest `Caused by` is the real failure.
2. **Read the class names in the trace.** They tell you which layer failed: `org.codehaus.groovy` = a library, `cloud.kubernetes` = platform config, `autoconfigure.cassandra` = Spring Boot wiring, `com.datastax` = the database driver, your package (`com.datastax.examples`) = your code.
3. **Note when it failed.** Bootstrap or environment phase (before the banner, or right after it) = configuration or classpath. After `Started ... in X seconds` = runtime: network, data, logic.
4. **Classify the error type:**

| Error | Usually means | First check |
| --- | --- | --- |
| `NoSuchMethodError`, `NoClassDefFoundError`, `ClassNotFoundException` | Two libraries at incompatible versions | `dependency:tree`, and `unzip -l <jar> \| grep <lib>` |
| `ConversionFailedException`, `Invalid boolean` | A property value is malformed | How the value was passed (shell quoting, env var name) |
| `BeanCreationException` … `Connection refused` | A dependency (DB, broker) isn’t reachable | Is it running? Right host and port? `nc -zv localhost 9042` |
| `Port already in use` | Another process holds the port | `ss -ltnp \| grep 8080`, then `stop-all` |
| `NamespaceResolutionFailedException`, `unable to find config` | A platform integration expects something that isn’t there | Profiles and environment variables for this environment |

5. **Check the artifact, not just the source.** If a fix “didn’t work”, confirm the running jar actually contains it (`clean package`, then `unzip -l`).

## Quick reference

**Start of every session** (from the repo root, `~/spring-k8s-cassandra-microservices`):

```bash
source scripts/local-env.sh
run-all
smoke-test
```

**`scripts/local-env.sh` commands**

| Command | Does |
| --- | --- |
| `run-all` | Cassandra, then product and order services, then gateway; waits for health; shows the log tail if one crashes |
| `svc-status` | Health of every service and Cassandra |
| `smoke-test` | Health checks, add a product and search for it through the gateway |
| `stop-all` / `stop-all --cass` | Stop the services (and Cassandra) |
| `cass-start`, `run-product`, `run-order`, `run-gateway` | Start one piece in the foreground, with live logs, for debugging |
| `tail -f logs/<service>.log` | Follow one service’s log |

**Ports**

| Service | App | Actuator |
| --- | --- | --- |
| gateway | 8080 | 8085 |
| product-service | 8083 (Swagger `/swagger-ui.html`) | 8084 |
| order-service | 8081 | 8082 |
| Cassandra | 9042 | – |

**Useful diagnostics**

```bash
docker exec cassandra nodetool status          # UN = up/normal
docker exec -it cassandra cqlsh                # CQL shell
ss -ltnp | grep -E '808[0-5]|9042'             # who is listening on which port
./mvnw -pl <module> dependency:tree -Dincludes=<group>:<artifact>
unzip -l <module>/target/*.jar | grep <library>  # what's actually inside the jar
```

**Linux and zsh gotchas**

- Always `source` the env script; running it as `./local-env.sh` loses the variables.
- zsh doesn’t split `$VAR` into words; prefer environment variables over a variable full of flags.
- `host.docker.internal` does not resolve on Linux by default; containers need `--add-host=host.docker.internal:host-gateway` (Level 2).
- After changing dependencies: `./mvnw clean package`, never just `package`.

## Known issues ahead

Problems we already know are coming, from reading the repo. Each moves into the issue log when we hit it.

| Phase | Expected problem | Planned fix |
| --- | --- | --- |
| 0 · Level 2 (containers) | `openjdk:11.0.7-jre-slim-buster` base image is deprecated and may not pull | `FROM eclipse-temurin:11-jre` in each Dockerfile |
| 0 · Level 2 | `docker` profile points at `host.docker.internal`, which Linux doesn’t resolve | `--add-host=host.docker.internal:host-gateway`, or put everything on one Docker network and use the container name `cassandra` |
| 0 · Level 2 | Gateway routes only exist in the Kubernetes ConfigMap | Pass routes as environment variables in `docker-compose.local.yml` |
| 0 · Level 3 (Kind) | README’s Cassandra operator manifest is from 2020 | Use a current operator (K8ssandra) or a single Cassandra StatefulSet; load images with `kind load docker-image` |
| 1 (AWS) | Services assume Kubernetes config | `aws` Spring profile with Kubernetes off and the Cassandra endpoint set |
| 1 | Simplilearn lab allows only t2/t3.micro | One service per instance; Cassandra heap capped, or Keyspaces in the personal account |
| 6 | Groovy 2.5 blocks Java 17 | Remove the transitive Groovy, then upgrade to Spring Boot 3 / Java 17 |
