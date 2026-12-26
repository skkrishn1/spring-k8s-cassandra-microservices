# AWS Architect Roadmap — From Local Run to Production on AWS

_Created 2 Dec 2026, last updated 25 Dec 2026. Live working copy is a Claude doc; this file is exported at the end of each session. Status summary: [PROGRESS.md](PROGRESS.md)._

## Roadmap at a glance

Eight phases take the repo from your laptop to a multi-Region AWS platform in about 16–18 weeks at 8–10 hours a week. Each phase ends with something working and something measured. Don't move on until its done-when list is ticked.

**Where we are (25 Dec 2026):** Phase 0, Level 1 complete. Next: the Phase 0 “break it” experiments, Level 2 (containers) and Level 3 (Kind). Progress in the repo: [docs/aws-roadmap/PROGRESS.md](https://github.com/skkrishn1/spring-k8s-cassandra-microservices/blob/master/docs/aws-roadmap/PROGRESS.md).

| Phase | Outcome | Weeks | Detail lives in |
| --- | --- | --- | --- |
| 0. Run locally | All three services and Cassandra running on your machine; every endpoint tested | 1 | This doc |
| 1. Baseline on AWS, by hand | Single-ASG stack in the console, end to end, then torn down | 2 | Runbook, Phase 1 |
| 2. Terraform + CI/CD | Same stack from code; GitHub Actions to ECR; Spinnaker deploys | 3 | Runbook, Phase 2 |
| 3. Option A | One ASG per service, warm pools, path routing | 1–2 | Playbook, Option A |
| 4. Option B | ECS on Fargate, Service Connect, Fargate Spot | 2 | Playbook, Option B |
| 5. Option C | EKS with Karpenter, reusing the repo's `deploy/` manifests | 3 | Playbook, Option C |
| 6. Hardening | Resilience4j, 3-node Cassandra, security layers, cost levers, chaos tests | 2 | Playbook, resilience/security/cost |
| 7. Multi-Region + exam | Pilot-light DR drill with measured RTO/RPO; Solutions Architect exam | 2 | Playbook, resilience |

**Companion docs:** the [manual launch + CI/CD runbook](https://claude.ai/artifact/JGBQDWGQBffqTFiG2V3VJr) has the click-by-click AWS steps; the [architecture playbook](https://claude.ai/artifact/33UJhFcsBXhVP26L1Droz3) has the trade-offs and interview answers; the [architecture canvas](https://claude.ai/artifact/NHCYTJb5CscR9F1sWD9Tuc) has the visuals.

## Phase 0 — run the repo locally

Start with **Level 1**: Cassandra in Docker, the three services as plain Java processes. It's the fastest way to see how the pieces talk, and you can debug in your IDE. Level 2 puts everything in containers (what EC2 and ECS will run). Level 3 is the repo's original Kubernetes path (a preview of Option C).

**What you need:** Git, Docker, JDK 11 or 17 (Temurin), curl. The repo includes the Maven wrapper (`mvnw` / `mvnw.cmd`), so no Maven install is needed. Either machine works; budget about 4 GB of RAM for Cassandra plus three JVMs. On Windows, run the commands below in Git Bash.

**Facts from the repo that shape these steps**

- Ports: gateway 8080 (Actuator 8085), product-service 8083 (Actuator 8084), order-service 8081 (Actuator 8082).
- Both data services create keyspace `betterbotz` and their tables on startup, so no manual CQL is needed.
- product-service defaults to `localhost:9042`, datacenter `dc1`. order-service needs its contact point and datacenter passed in.
- The gateway's routes exist only in the Kubernetes ConfigMap, so locally you pass them on the command line.

### Level 1 — services as Java processes

**Tested on Linux (25 Dec 2026):** the steps below needed four adjustments, now built into `scripts/local-env.sh` in the repo (`source scripts/local-env.sh`, then `run-all`). Run the jars on **Java 11** (Groovy 2.5 in the dependencies crashes on 17); switch **Spring Cloud Kubernetes off** with `SPRING_CLOUD_KUBERNETES_*_ENABLED=false` environment variables; the root `pom.xml` now uses **Cassandra driver 4.14.1**; and always build with `./mvnw clean package`. See the repo README for Linux, macOS and Windows steps.

**1. Clone and build**

```bash
git clone https://github.com/skkrishn1/spring-k8s-cassandra-microservices.git
cd spring-k8s-cassandra-microservices
./mvnw -q package -DskipTests        # Windows cmd: mvnw.cmd -q package -DskipTests
```

**2. Start Cassandra (one node is enough locally)**

```bash
docker run -d --name cassandra -p 9042:9042 \
  -e CASSANDRA_DC=dc1 -e CASSANDRA_ENDPOINT_SNITCH=GossipingPropertyFileSnitch \
  -e MAX_HEAP_SIZE=1G -e HEAP_NEWSIZE=200M cassandra:3.11

# wait until it reports UN (Up/Normal), about 60–90 s
docker exec cassandra nodetool status
```

**3. Start product-service (terminal 1)**

```bash
java -jar microservice-spring-boot/target/microservice-spring-boot-1.0-SNAPSHOT.jar
```

Wait for `Started ...Application`; it creates `betterbotz.products` on first start.

**4. Start order-service (terminal 2)**

```bash
java -jar microservice-spring-data/target/microservice-spring-data-1.0-SNAPSHOT.jar \
  --spring.data.cassandra.contact-points=127.0.0.1 \
  --spring.data.cassandra.port=9042 \
  --spring.data.cassandra.local-datacenter=dc1
```

**5. Start the gateway with local routes (terminal 3)**

```bash
java -jar gateway-service/target/gateway-service-1.0-SNAPSHOT.jar \
  --spring.cloud.gateway.routes[0].id=products \
  --spring.cloud.gateway.routes[0].uri=http://localhost:8083 \
  --spring.cloud.gateway.routes[0].predicates[0]=Path=/api/products/** \
  --spring.cloud.gateway.routes[1].id=orders \
  --spring.cloud.gateway.routes[1].uri=http://localhost:8081 \
  --spring.cloud.gateway.routes[1].predicates[0]=Path=/api/orders/**
```

If a jar name differs, run `ls */target/*.jar` and use what's there. Next, run the test checklist below.

### Level 2 — everything in containers

This is what an EC2 instance or an ECS task will run, so it's the real rehearsal for Phase 1.

```bash
docker network create app
docker rm -f cassandra && docker run -d --name cassandra --network app \
  -e CASSANDRA_DC=dc1 -e CASSANDRA_ENDPOINT_SNITCH=GossipingPropertyFileSnitch \
  -e MAX_HEAP_SIZE=1G -e HEAP_NEWSIZE=200M cassandra:3.11

docker build -t product-service:local microservice-spring-boot
docker build -t order-service:local   microservice-spring-data
docker build -t gateway-service:local gateway-service

# arguments after the image name are passed to Spring Boot
docker run -d --name product --network app -p 8083:8083 -p 8084:8084 product-service:local \
  --cassandra.contact-points=cassandra
docker run -d --name order --network app -p 8081:8081 -p 8082:8082 order-service:local \
  --spring.data.cassandra.contact-points=cassandra --spring.data.cassandra.local-datacenter=dc1
docker run -d --name gateway --network app -p 8080:8080 -p 8085:8085 gateway-service:local \
  --spring.cloud.gateway.routes[0].id=products --spring.cloud.gateway.routes[0].uri=http://product:8083 \
  --spring.cloud.gateway.routes[0].predicates[0]=Path=/api/products/** \
  --spring.cloud.gateway.routes[1].id=orders --spring.cloud.gateway.routes[1].uri=http://order:8081 \
  --spring.cloud.gateway.routes[1].predicates[0]=Path=/api/orders/**

docker logs -f product      # watch startup
```

If `docker build` can't pull `openjdk:11.0.7-jre-slim-buster` (deprecated), change the first line of each Dockerfile to `FROM eclipse-temurin:11-jre`. That's the same change the runbook asks for.

**Turn it into a `docker-compose.local.yml`** once it works: four services on one network. That file is your first reusable artifact, and the user data script on EC2 is almost the same commands.

### Level 3 — local Kubernetes (optional, preview of Option C)

Enable Kubernetes in Docker Desktop (or use minikube) and follow the repo README's Kubernetes section: namespaces, a Cassandra operator, then `kubectl apply -f deploy/...` for each service. Expect some fixes: the README's operator manifest is from 2020. Do this later, just before Phase 5.

## Local test checklist

Run these against Level 1, then again against Level 2. Every call through port 8080 proves the gateway routing; calls to 8083 and 8081 test each service directly.

**Health**

- [ ] `curl localhost:8084/actuator/health`, `localhost:8082/actuator/health` and `localhost:8085/actuator/health` all return `{"status":"UP"}`.

**Products (product-service, Cassandra Java driver)**

```bash
curl -i -X POST -H "Content-Type: application/json" \
  -d '{"name":"mobile","id":"123e4567-e89b-12d3-a456-556642440000","description":"iPhone","price":"500.00"}' \
  http://localhost:8080/api/products/add
curl -i http://localhost:8080/api/products/search/mobile
curl -i http://localhost:8080/api/products/search/mobile/123e4567-e89b-12d3-a456-556642440000
```

- [ ] The add returns **201 Created** with the product as JSON.
- [ ] The search returns it, and the response carries an `X-Trace-Id` header (from your `TraceIdFilter`).
- [ ] Validation works: post `{"name":""}` and get **400** with a Problem+JSON body listing the bad fields.
- [ ] Not found works: search an unknown id and get **404** Problem+JSON, not an empty 200.
- [ ] Swagger UI opens at `http://localhost:8083/swagger-ui.html`.

**Orders (order-service, Spring Data Cassandra + Spring Data REST)**

```bash
curl -i -H "Content-Type: application/json" \
  -d '{"key":{"orderId":"123e4567-e89b-12d3-a456-556642440000","productId":"123e4567-e89b-12d3-a456-556642440000"},"productName":"iPhone","productPrice":"500.00","productQuantity":1,"addedToOrderTimestamp":"2026-12-02T11:21:59.001+0000"}' \
  http://localhost:8080/api/orders/add
curl -i "http://localhost:8080/api/orders/search/order-by-id?orderId=123e4567-e89b-12d3-a456-556642440000"
curl -i "http://localhost:8080/api/orders/search/name-and-price-only?orderId=123e4567-e89b-12d3-a456-556642440000&projection=product-name-and-price"
```

- [ ] The order is saved and returned by both searches; the projection returns only name and price.
- [ ] Delete it: `curl -X DELETE "http://localhost:8080/api/orders/delete/order?orderId=123e4567-e89b-12d3-a456-556642440000"`.

**Look inside Cassandra**

- [ ] `docker exec -it cassandra cqlsh -e "DESCRIBE KEYSPACE betterbotz; SELECT * FROM betterbotz.products;"` shows the tables and your rows. Note the primary keys: products are partitioned by `name`, orders by `order_id`. That's why the APIs search by those fields.

**Break it on purpose (your first resilience lesson)**

- [ ] `docker stop cassandra`, then call a search. Note how long it hangs and what error comes back. That delay is what the gateway timeouts and circuit breaker in Phase 6 fix.
- [ ] Stop product-service and call it through the gateway. Note the status code; a real fallback should return a clean 503.
- [ ] Start Cassandra again. Do the services recover on their own, or do they need a restart?

Write down what you saw in each of the last three checks. These observations are the "before" picture for your resilience story.

## Execution plan per phase

Each phase lists its goal, the tasks in order, and when it's done. Tick tasks here as you go; this doc is your progress log.

### Phase 0 — run locally (week 1)

**Goal:** understand how the services, gateway and Cassandra fit together before any cloud.

- [x] Level 1 running; full local test checklist passed
- [ ] Level 2 running in containers; checklist passed again through port 8080
- [ ] `docker-compose.local.yml` committed to the repo
- [ ] Notes on the three "break it" experiments

**Progress (25 Dec 2026):** Level 1 done on the Linux laptop. All three services healthy; every check in the local test checklist passed through the gateway on 8080. Six issues found and fixed along the way (Java 11 to run, Spring Cloud Kubernetes off locally, Cassandra driver 4.14.1, `clean package`). Code fixes, `scripts/local-env.sh`, `PROGRESS.md`, `TROUBLESHOOTING.md` and a new README are in the repo (PRs [#4](https://github.com/skkrishn1/spring-k8s-cassandra-microservices/pull/4), [#5](https://github.com/skkrishn1/spring-k8s-cassandra-microservices/pull/5), [#6](https://github.com/skkrishn1/spring-k8s-cassandra-microservices/pull/6)). Details: [AWS Roadmap Troubleshooting Notes](https://claude.ai/artifact/7MWbKUznQaqen4F2pkpRV8). **Next:** the three “break it” experiments, then Level 2.

**Done when:** you can draw the request path from memory and explain each Cassandra primary key.

### Phase 1 — baseline on AWS, by hand (weeks 2–3)

**Goal:** every exam service clicked through once, end to end.

- [ ] Repo prep: `aws` profile, gateway routes for `aws`, `eclipse-temurin` base image
- [ ] Runbook Phase 1, Steps 1–8 (VPC to ASG); app answers through the ALB
- [ ] Steps 9–12 (API Gateway, WAF, Route 53, CloudWatch + SNS)
- [ ] Verify checklist (self-healing, scale-out, scale-in, WAF, throttling, alerting), then teardown

**Done when:** all verify boxes ticked, and the bill for the phase is under your budget alert.

**Reference:** the AWS guide [Example: VPC with servers in private subnets and NAT](https://docs.aws.amazon.com/vpc/latest/userguide/vpc-example-private-subnets-nat.html) is the official version of Steps 1–8. Follow its steps, then add our extras: data subnets, `sg-cassandra`, Spinnaker subnet tags and the edge layer. Two differences to remember: AWS uses one NAT gateway per AZ (the runbook uses one to save cost, so say "one per AZ" in interviews), and its procedure turns off DNS hostnames, which you must turn back on once you add interface endpoints for ECR, SSM or Logs.

### Phase 2 — Terraform and CI/CD (weeks 4–6)

**Goal:** the same stack from code, and merges that deploy themselves.

- [ ] `platform-infra` repo: bootstrap state bucket, modules, `envs/dev`
- [ ] `terraform apply` from an empty account; `destroy` leaves nothing billing
- [ ] GitHub Actions: build, test, Sonar, Trivy, push SHA-tagged images via OIDC
- [ ] Spinnaker on the Minisforum; `deploy-dev` pipeline; a rollback tried

**Done when:** a commit reaches AWS with no manual step, and a rollback takes minutes.

### Phase 3 — Option A, ASG per service (weeks 7–8)

- [ ] One reusable Terraform ASG module, used three times
- [ ] ALB path routing; internal ALB for gateway → services
- [ ] Scaling on `ALBRequestCountPerTarget`; a warm pool on one service
- [ ] Measure scale-out time with and without the warm pool

**Done when:** a load test on orders scales only the order ASG.

### Phase 4 — Option B, ECS on Fargate (weeks 9–10)

- [ ] By hand first: cluster, three task definitions, services, Service Connect
- [ ] Then Terraform; deploys with the ECS deployment circuit breaker
- [ ] Graviton (ARM) task definitions via multi-arch images; Fargate Spot above a base of 2
- [ ] Push a broken image and watch the circuit breaker roll it back

**Done when:** scale-out time and monthly cost are measured and compared with Option A.

### Phase 5 — Option C, EKS with Karpenter (weeks 11–13)

- [ ] Level 3 locally first (the repo's `deploy/` manifests on Docker Desktop Kubernetes)
- [ ] EKS with `eksctl`, then Terraform; AWS Load Balancer Controller; Pod Identity
- [ ] HPA per service; Karpenter NodePool with Spot and Graviton; topology spread and PDBs
- [ ] Network policies so only the gateway can reach the services
- [ ] One Kubernetes version upgrade with no downtime

**Done when:** you can explain, with your own numbers, when you'd pick A, B or C.

### Phase 6 — hardening (weeks 14–15)

- [ ] Gateway timeouts + Resilience4j circuit breaker with fallback; graceful shutdown; liveness/readiness groups
- [ ] Cassandra: 3 nodes across 3 AZs, RF 3, `LOCAL_QUORUM` (or Keyspaces)
- [ ] Security: secrets in Secrets Manager, VPC endpoints, GuardDuty, Security Hub, image scanning gate
- [ ] Cost: tags, Budgets, Compute Optimizer review, nightly non-prod shutdown
- [ ] Fault Injection Service experiments: kill tasks, block an AZ, add Cassandra latency

**Done when:** you rerun the Phase 0 "break it" experiments and the results are measurably better.

### Phase 7 — multi-Region and exam (weeks 16–17)

- [ ] Pilot-light second Region from the same Terraform; data replicated; Route 53 failover
- [ ] Failover drill with measured RTO and RPO
- [ ] Solutions Architect – Associate practice exams, then the exam
- [ ] Write the portfolio: one decision record per phase + the architecture canvas

**Done when:** you can give the two-minute pitch with real numbers in every slot.

## Study plan

Split each week roughly 70% building and 30% studying, and study the concept just before you build it. The schedule assumes 8–10 hours a week; stretch it rather than skip the measuring.

| Week | Study (read or watch) | Build | Write down |
| --- | --- | --- | --- |
| 1 | Cassandra data modelling (partition keys, replication); Spring Cloud Gateway basics; Docker networking | Phase 0, Levels 1–2 | Request path diagram; "break it" results |
| 2 | VPC, subnets, route tables, NAT, security groups vs NACLs | VPC, security groups, ECR, IAM role | Why private subnets; what each SG allows |
| 3 | EC2, launch templates, user data, ALB, Auto Scaling policies, health checks | Cassandra node, launch template, ALB, ASG, API Gateway, WAF, alarms | Scale-out time; health-check tuning |
| 4 | Terraform basics: providers, state, modules, `import` | `bootstrap` + network/security modules | Remote state and locking explained |
| 5 | IAM deep dive: roles, policies, OIDC federation | Remaining modules; GitHub Actions CI with OIDC | Why no long-lived keys |
| 6 | Spinnaker concepts: applications, clusters, server groups, pipelines; deployment strategies | Spinnaker on Minisforum; `deploy-dev` pipeline | Red/black vs rolling vs canary |
| 7–8 | ELB routing rules, warm pools, Savings Plans vs Spot | Option A | Option A decision record |
| 9–10 | ECS concepts: task definitions, services, capacity providers, Service Connect | Option B | Option B decision record + cost compare |
| 11 | Kubernetes core: pods, deployments, services, probes, HPA | Level 3 locally | Probes and HPA explained |
| 12–13 | EKS networking (VPC CNI), Pod Identity, Karpenter, network policies, upgrades | Option C | Option C decision record |
| 14 | Resilience patterns (timeouts, circuit breakers, bulkheads, retries with jitter); Cassandra consistency levels | Phase 6 resilience; FIS experiments | Before/after numbers |
| 15 | Well-Architected Security and Cost pillars | Phase 6 security and cost | Security layers; cost per 1,000 requests |
| 16 | DR strategies; Route 53 routing policies; cross-Region replication | Pilot-light Region; failover drill | Measured RTO/RPO |
| 17 | Exam guide review; practice exams; weak-area review | Portfolio and two-minute pitch | Final decision records |

**Weekly rhythm:** one evening of study notes, two build sessions, and 30 minutes at the end of the week turning results into a decision record. Say the week's lesson out loud in under two minutes; if you can't, it isn't learned yet.

## Key learnings and what else you need to know

**What each phase teaches you**

| Phase | Key learnings |
| --- | --- |
| 0. Local | How a gateway routes; how query patterns dictate Cassandra keys; how a missing timeout turns a slow database into a hung service |
| 1. Baseline | Network isolation by tiers; how health checks drive self-healing; why scale-out takes minutes; what bills while idle |
| 2. Terraform + CI/CD | State is the source of truth; separating infra from app pipelines; immutable deploys and fast rollback; keyless CI with OIDC |
| 3. Option A | Scaling per service; choosing the right scaling metric; warm pools; mixing pricing models |
| 4. Option B | Serverless containers; per-task roles and security groups; deployment safety built into the platform; Spot interruption handling |
| 5. Option C | Declarative operations; pod vs node scaling; policy enforcement; the real cost of running Kubernetes (upgrades, add-ons) |
| 6. Hardening | Resilience is designed and tested, not assumed; defence in depth; cost as a design input |
| 7. Multi-Region | RTO/RPO as business decisions; the cost of each DR tier; failover is only real once drilled |

**What the build won't teach you, but architects are expected to know**

- **Networking fundamentals:** CIDR maths, DNS resolution, TLS handshakes, HTTP/2, load-balancing algorithms. Most production incidents trace back here.
- **Data trade-offs:** CAP and consistency levels, when Cassandra is the wrong choice (joins, ad-hoc queries, strong transactions), and when to pick DynamoDB, Aurora or Keyspaces instead.
- **Event-driven design:** SQS, SNS, EventBridge and Kafka/MSK; idempotency and the outbox pattern. Many "scale this" questions are really "make this asynchronous".
- **Observability:** OpenTelemetry tracing, SLOs and error budgets, the four golden signals.
- **Identity at scale:** AWS Organizations, SCPs, IAM Identity Center, and how a multi-account landing zone (Control Tower) is laid out.
- **Governance and compliance:** tagging standards, AWS Config rules, audit trails. Expected knowledge in regulated banking.
- **Communication:** decision records, C4-style diagrams, and explaining trade-offs to non-engineers. This is what separates a senior architect from a strong engineer.

## Resources

Start with the official sources; use the books for depth. These are well-known references rather than pages checked today, so if a link has moved, search the title.

| Area | Resource | Use it for |
| --- | --- | --- |
| Architecture | [AWS Well-Architected Framework](https://aws.amazon.com/architecture/well-architected/) | The six pillars; the vocabulary interviewers use |
| Architecture | [Amazon Builders' Library](https://aws.amazon.com/builders-library/) | How Amazon builds for resilience: timeouts, retries, backoff, load shedding |
| Architecture | [AWS Architecture Center](https://aws.amazon.com/architecture/) | Reference architectures and diagrams |
| Training | [AWS Skill Builder](https://skillbuilder.aws/) | Official courses, labs and practice exams |
| Exam | [Solutions Architect – Associate](https://aws.amazon.com/certification/certified-solutions-architect-associate/) | Exam guide and domains |
| ECS | [ECS Workshop](https://ecsworkshop.com/) | Hands-on ECS and Fargate labs |
| EKS | [EKS Workshop](https://www.eksworkshop.com/) | Hands-on EKS, Karpenter, security labs |
| Terraform | [Terraform AWS tutorials](https://developer.hashicorp.com/terraform/tutorials/aws-get-started) | State, modules, AWS provider basics |
| Spinnaker | [Spinnaker docs](https://spinnaker.io/docs/) | Concepts, AWS and Kubernetes providers, pipelines |
| Resilience | [Resilience4j docs](https://resilience4j.readme.io/) | Circuit breaker, bulkhead, retry, time limiter |
| Cassandra | [Apache Cassandra docs](https://cassandra.apache.org/doc/latest/) | Data modelling, consistency, operations |
| SRE | [Google SRE books (free online)](https://sre.google/books/) | SLOs, error budgets, incident response |
| Book | *Designing Data-Intensive Applications*, Martin Kleppmann | Data systems, replication, consistency trade-offs |
| Book | *Release It!*, Michael Nygard | Stability patterns: the origin of circuit breakers and bulkheads |
| Book | *Fundamentals of Software Architecture*, Richards & Ford | Architecture characteristics and trade-off analysis |
| Networking | [AWS example: VPC with servers in private subnets and NAT](https://docs.aws.amazon.com/vpc/latest/userguide/vpc-example-private-subnets-nat.html) | The official reference for Phase 1: subnets, route tables, NAT per AZ, S3 endpoint, ALB + ASG, security group rules, cleanup order |

**How to use them:** read the Well-Architected pillar that matches the week's phase, do the matching workshop module, then build it your way in this repo. Copying a workshop teaches the tool; rebuilding it in your own project teaches the architecture.
