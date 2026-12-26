# AWS Architect Roadmap: Progress

This repo is the vehicle for a hands-on AWS Solutions Architect learning programme: take three Spring Boot
microservices and Cassandra from a laptop to a production-style, multi-AZ (and later multi-Region) platform
on AWS, comparing three compute options along the way. It also prepares for the AWS Certified Solutions
Architect – Associate exam (SAA-C03).

_Last updated: 25 Dec 2026_

Full plan (phases, checklists, study plan): [ROADMAP.md](ROADMAP.md). Issues and fixes: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

## Where we are

**Phase 0 (run locally), Level 1 done.** All three services run as Java processes against Cassandra in Docker,
and every local test passes through the gateway.

| Phase | Outcome | Status |
| --- | --- | --- |
| **0. Run locally** | All services + Cassandra on the laptop; every endpoint tested | **In progress**: Level 1 ✅, Level 2 (containers) next, Level 3 (Kind) after |
| 1. Baseline on AWS, by hand | Single-ASG stack in the console, end to end, then torn down | Not started |
| 2. Terraform + CI/CD | Same stack from code; GitHub Actions → ECR; Spinnaker deploys | Not started |
| 3. Option A: EC2 ASG per service | One ASG per service, warm pools, ALB path routing | Not started |
| 4. Option B: ECS on Fargate | ECS services, Service Connect, Fargate Spot | Not started |
| 5. Option C: EKS | EKS with Karpenter, reusing the `deploy/` manifests | Not started |
| 6. Hardening | Resilience4j, 3-node Cassandra, security layers, cost levers, chaos tests | Not started |
| 7. Multi-Region + exam | Pilot-light DR drill with measured RTO/RPO; SAA-C03 | Not started |

## Phase 0, Level 1: what was done

**Setup:** Pop!_OS (Ubuntu 22.04), zsh, Docker, Kind/kubectl. JDK 17 builds; JDK 11 runs the services.

**Run it:**

```bash
source scripts/local-env.sh   # Java 11, Kubernetes config off, helper commands
run-all                       # Cassandra → product + order services → gateway, waits for health
smoke-test                    # health checks + add/search a product through the gateway
stop-all --cass               # stop everything
```

**Verified:**

- Actuator health UP on 8084 (product), 8082 (order), 8085 (gateway)
- Product add → `201 Created`, search → `200 OK`, both through the gateway on 8080, with `X-Trace-Id` headers
- Validation errors → `400` Problem+JSON; unknown id → `404` Problem+JSON; Swagger UI on 8083
- Orders: add, search by order id, name-and-price projection
- Cassandra schema checked with `cqlsh`: `products` partitioned by `name`; `orders` partitioned by `order_id`,
  clustered by `product_id`

## Issues found and fixed

Full write-ups (exact errors, root causes, commands, lessons): [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

| # | Symptom | Root cause | Fix |
| --- | --- | --- | --- |
| 1 | `./mvnw: Permission denied` | Wrapper committed without the execute bit | `chmod +x mvnw` + `git update-index --chmod=+x mvnw` |
| 2 | `GroovyBugError` at startup on Java 17 | Transitive `groovy-2.5.7` can't run on Java 17 | Run on Java 11 for now (remove Groovy / upgrade in Phase 6) |
| 3 | `NamespaceResolutionFailedException: unresolved namespace` | Spring Cloud Kubernetes expects a cluster | `SPRING_CLOUD_KUBERNETES_*_ENABLED=false` env vars (in `scripts/local-env.sh`) |
| 4 | `Invalid boolean value 'false --spring...'` | zsh doesn't word-split `$VAR` | Use environment variables instead of a flags variable |
| 5 | `NoSuchMethodError: ConfigFactory.defaultReferenceUnresolved()` | Cassandra driver pinned to 4.8.0 after the Spring Boot 2.7 upgrade (brings Config 1.3.4) | `cassandra-java-driver.version` → **4.14.1**, `native-protocol` → **1.5.1** |
| 6 | Same error after the fix | Stale jar from `package` without `clean` | `./mvnw clean package` |

## Next steps

1. **Phase 0 resilience baseline:** stop Cassandra, stop product-service, and record timings, status codes and
   recovery behaviour (the "before" picture for Phase 6).
2. **Phase 0 Level 2:** Dockerfiles on `eclipse-temurin:11-jre`, `docker-compose.local.yml`, and a fix for
   `host.docker.internal` not resolving on Linux.
3. **Phase 0 Level 3:** run the `deploy/` manifests on a local **Kind** cluster (preview of Option C).
4. **Phase 1 prep:** `local` and `aws` Spring profiles so the same jar runs anywhere without extra flags.

## Known issues ahead

| Phase | Expected problem | Planned fix |
| --- | --- | --- |
| 0 · Level 2 | `openjdk:11.0.7-jre-slim-buster` base image is deprecated | `FROM eclipse-temurin:11-jre` |
| 0 · Level 2 | `docker` profile uses `host.docker.internal` (not resolvable on Linux) | `--add-host=host.docker.internal:host-gateway`, or one Docker network with the container name |
| 0 · Level 2 | Gateway routes only exist in the Kubernetes ConfigMap | Routes as environment variables in compose |
| 0 · Level 3 | README's Cassandra operator manifest is from 2020 | Current operator (K8ssandra) or a simple StatefulSet; `kind load docker-image` |
| 1 | Services assume Kubernetes config | `aws` Spring profile |
| 6 | Groovy 2.5 blocks Java 17 | Remove the transitive dependency; Spring Boot 3 / Java 17 |

## Target architecture

Route 53 → WAF → API Gateway (HTTP API, VPC link) → private ALB → three services (EC2 ASG, then ECS Fargate,
then EKS) → Cassandra (self-managed, 3 AZs) or Amazon Keyspaces. CI/CD: GitHub Actions (OIDC) → ECR →
Spinnaker; infrastructure in Terraform. Observability: CloudWatch, X-Ray, CloudTrail.
