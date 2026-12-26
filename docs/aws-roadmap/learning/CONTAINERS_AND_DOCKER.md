# Virtualization, Containers and Docker: Foundations Before Kubernetes

_Last updated: 25 Dec 2026. Part of the [AWS architect roadmap](../ROADMAP.md)._

Kubernetes only schedules containers; it doesn’t explain what a container is. Interviewers test the layer underneath: how a VM differs from a container, what isolates a container, why an image is built in layers, and how a JVM behaves under a memory limit. This doc covers that layer, using the repo’s own Dockerfiles and the problems already met in Phase 0.

| Topic | Where it shows up in the roadmap |
| --- | --- |
| Virtualization, hypervisors | EC2 instances (Phase 1, Option A), Nitro, Fargate isolation |
| Containers, images, Dockerfiles | Phase 0 Level 2, ECR, every later phase |
| Docker networking and storage | Level 2 `docker-compose.local.yml`, Cassandra data |
| JVM in containers | Sizing ECS tasks and Kubernetes pods for the Spring Boot services |
| VM vs container vs serverless | Choosing between Options A, B, C and Lambda |

Read it before Level 2; the [Kubernetes concepts doc](KUBERNETES_CONCEPTS.md) builds on it, and the [Containers on AWS lab series](https://claude.ai/artifact/EphqkPe1ReQLATBF5DtnHg) applies it on AWS.

## Virtualization: hypervisors and VMs

Virtualization splits one physical server into several **virtual machines (VMs)**, each with its own operating system kernel. A **hypervisor** sits between the hardware and the VMs and gives each one virtual CPUs, memory, disks and network cards.

| Type | Runs on | Examples | Where you meet it |
| --- | --- | --- | --- |
| **Type 1 (bare metal)** | Directly on the hardware | KVM, Xen, VMware ESXi, Hyper-V, AWS Nitro hypervisor | Every EC2 instance, data centres |
| **Type 2 (hosted)** | On top of a normal OS | VirtualBox, VMware Workstation, Parallels | Running Linux on a laptop |

**Hardware support:** modern CPUs have virtualization extensions (Intel VT-x, AMD-V) so guest code runs at near-native speed; the hypervisor only steps in for privileged operations. That’s why VMs today cost a few percent of performance, not half.

**What a VM gives you:** strong isolation (separate kernels, so a kernel bug in one guest can’t reach another), any OS (Windows next to Linux), and live migration. **What it costs:** each VM boots a full OS (tens of seconds, hundreds of MB of RAM before your app starts) and is patched like a server.

**On AWS:**

- **Nitro System** runs every current EC2 instance type. Networking, storage (EBS) and security are offloaded to dedicated Nitro cards, and a thin KVM-based hypervisor does little else, so nearly all of the server’s CPU and memory go to your instance. Bare-metal instance types (`.metal`) skip the hypervisor entirely.
- **Firecracker** is AWS’s open-source *microVM* technology. It boots a minimal VM in about 125 milliseconds with a few MB of overhead. **Lambda** and **Fargate** use it, so each function or task gets VM-level isolation from other customers with container-like speed.
- **Interview line:** “Fargate tasks don’t share a kernel with other customers. Each runs in its own Firecracker microVM, which is why AWS can offer serverless containers safely on shared hardware.”

**On your laptop:** Docker Desktop on Mac and Windows runs a small Linux VM, because containers need a Linux kernel. On your Pop!\_OS laptop, Docker runs natively: containers use the host’s own kernel. That difference explains several Phase 0 surprises, such as `host.docker.internal` working out of the box on Mac and Windows but not on Linux.

## VM stack vs container stack

![Virtual machines vs containers: where the kernel sits](images/vm-vs-container.png)

Virtual machines\
Containers\
VM 1 · App + JVM · Libs, JRE · Guest OS kernel\
VM 2 · App + JVM · Libs, JRE · Guest OS kernel\
Hypervisor (KVM, Nitro)\
Hardware: CPU, memory, disk, NIC\
Container 1 · App + JVM · Libs, JRE\
Container 2 · App + JVM · Libs, JRE\
Container runtime: containerd + runc\
Host Linux kernel (shared)\
Hardware: CPU, memory, disk, NIC\
Each VM boots its own kernel:\
strong isolation, slower start\
One kernel for all containers:\
isolated by namespaces and cgroups

The highlighted layer is the difference: two VMs run two kernels behind a hypervisor, while two containers are two fenced-off processes on one kernel. That’s why containers start in milliseconds and pack densely, and why VMs (or Firecracker microVMs) are used where tenants must not share a kernel.

## How containers work

A container is **just a Linux process** that the kernel fences off. Nothing is emulated and there’s no second kernel: two Linux features plus a layered filesystem do all the work.

**1. Namespaces: what a process can see**

| Namespace | Isolates | Effect inside the container |
| --- | --- | --- |
| PID | Process IDs | Your Java app is PID 1 and can’t see host processes |
| NET | Network stack | Its own interfaces, IP and ports (8083 inside doesn’t clash with the host) |
| MNT | Mounts | Its own root filesystem from the image |
| UTS | Hostname | Its own hostname (the container ID by default) |
| IPC | Shared memory, semaphores | No cross-talk with other processes |
| USER | User IDs | Root inside can map to an unprivileged user outside (rootless containers) |
| cgroup | cgroup view | Sees only its own resource limits |

**2. cgroups (control groups): how much it can use.** Limits and accounting for CPU, memory, disk I/O and process count. `docker run --memory 768m --cpus 1` writes cgroup limits; exceeding memory gets the process killed by the kernel’s **OOM killer** (exit code 137). Kubernetes `resources.limits` and ECS task sizes become exactly these cgroup settings.

**3. Layered filesystem (overlayfs): what it runs from.** An image is a stack of read-only layers, one per Dockerfile instruction that changes files. A running container adds one thin writable layer on top (copy-on-write). Ten containers from the same image share the read-only layers on disk; anything written to the writable layer is lost when the container is removed, which is why databases need volumes.

**4. Standards and runtimes**

| Piece | Role |
| --- | --- |
| **OCI image spec** | The image format: layers plus a JSON config (entrypoint, env, ports). Any registry and runtime understands it. |
| **OCI runtime spec + runc** | `runc` is the low-level tool that creates the namespaces and cgroups and starts the process. |
| **containerd** | The daemon that pulls images and manages container lifecycles, calling runc. Docker and Kubernetes both use it. |
| **Docker Engine (dockerd)** | Developer tooling on top of containerd: build, networks, volumes, Compose. |
| **Kubernetes kubelet** | Talks to containerd through the CRI (Container Runtime Interface). Kubernetes dropped its Docker shim in 1.24, but images built with Docker run unchanged because they’re OCI images. |

**Interview line:** “A container shares the host kernel and is isolated by namespaces for visibility and cgroups for resources, so it starts in milliseconds. A VM has its own kernel behind a hypervisor, so it isolates more strongly but starts in tens of seconds.”

## Docker: architecture, images and Dockerfiles

**Architecture:** the `docker` CLI is a client. It sends REST calls over a Unix socket (`/var/run/docker.sock`) to the **Docker daemon** (`dockerd`), which builds images, manages networks and volumes, and asks containerd to run containers. Images come from a **registry**: Docker Hub, Amazon ECR, GitHub Container Registry. Anyone who can write to `docker.sock` effectively has root on the host, so never mount it into a container casually.

**Image vocabulary**

| Term | Meaning | Example |
| --- | --- | --- |
| Image | Read-only template: layers + config | `spring-boot-service` |
| Tag | A movable label on an image version | `:1.0.0-SNAPSHOT`, `:latest` (avoid in production) |
| Digest | Immutable content hash; pins an exact image | `@sha256:4f2a…` |
| Layer | One cached filesystem change | The `COPY` of the 113 MB jar |
| Base image | What `FROM` starts from | `eclipse-temurin:11-jre` |

**The repo's Dockerfile today** (same pattern in all three services):

```dockerfile
FROM openjdk:11.0.7-jre-slim-buster    # deprecated image, 2020-era Debian with old CVEs
EXPOSE 8083
EXPOSE 8084
WORKDIR /app
ARG JAR=microservice-spring-boot-1.0-SNAPSHOT.jar
COPY /target/$JAR /app.jar             # needs the jar built on the host first
ENTRYPOINT ["java","-jar","/app.jar"]   # runs as root, no JVM container flags
```

**A better version for Level 2** (multi-stage: build inside Docker, run on a small JRE, as a non-root user):

```dockerfile
# Stage 1: build with the Maven wrapper (cached dependency layer first)
FROM eclipse-temurin:11-jdk AS build
WORKDIR /src
COPY mvnw pom.xml ./
COPY .mvn .mvn
COPY microservice-spring-boot/pom.xml microservice-spring-boot/
COPY microservice-spring-data/pom.xml microservice-spring-data/
COPY gateway-service/pom.xml gateway-service/
RUN ./mvnw -q -B dependency:go-offline -pl microservice-spring-boot -am
COPY microservice-spring-boot/src microservice-spring-boot/src
RUN ./mvnw -q -B -DskipTests package -pl microservice-spring-boot -am

# Stage 2: run
FROM eclipse-temurin:11-jre
RUN useradd --system --uid 10001 app
WORKDIR /app
COPY --from=build /src/microservice-spring-boot/target/microservice-spring-boot-1.0-SNAPSHOT.jar app.jar
USER 10001
EXPOSE 8083 8084
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "/app/app.jar"]
```

Build it from the repo root (the build needs the parent pom): `docker build -f microservice-spring-boot/Dockerfile.prod -t spring-boot-service:local .`

**Best practices that come up in interviews**

1. **Order layers from least to most often changed.** Dependencies before source code, so a code change doesn't re-download every jar.
2. **Multi-stage builds.** The JDK and Maven stay in the build stage; the final image carries only the JRE and the jar.
3. **Small, maintained base images.** `eclipse-temurin:11-jre` instead of the deprecated `openjdk` images; distroless or Alpine for even less surface, at some debugging cost.
4. **Non-root user**, and no secrets in the image (no `ENV DB_PASSWORD=`; layers keep everything).
5. **`.dockerignore`** to keep `target/`, `.git` and logs out of the build context.
6. **Pin versions or digests**, never `latest` in production; scan images (ECR scanning, Trivy).
7. **One process per container**, logs to stdout, configuration through environment variables.
8. **Exec-form `ENTRYPOINT`** (JSON array) so Java is PID 1 and receives `SIGTERM` for graceful shutdown.

**Everyday commands:** `docker build`, `docker images`, `docker run -d -p 8083:8083 --name prod <image>`, `docker ps`, `docker logs -f prod`, `docker exec -it prod sh`, `docker inspect prod`, `docker history <image>` (see the layers and their sizes), `docker stats`, `docker system prune`.

## Docker networking and storage

**Network drivers**

| Driver | What it does | When to use |
| --- | --- | --- |
| `bridge` (default) | Private network on the host; containers get internal IPs; reach them from the host with `-p host:container` | Most local work |
| User-defined bridge | Like `bridge`, plus **DNS by container name** | Always, for multi-container apps (Compose creates one for you) |
| `host` | Container shares the host’s network stack; no port mapping | Max network performance, Linux only |
| `none` | No network | Batch jobs that must stay offline |
| `overlay` | Spans several hosts | Docker Swarm (Kubernetes uses its own CNI instead) |

**Port mapping:** `-p 8080:8080` publishes container port 8080 on the host. `EXPOSE` in a Dockerfile is only documentation; it publishes nothing.

**Container-to-container:** on the default bridge, containers can only find each other by IP. On a user-defined network they find each other by name:

```bash
docker network create betterbotz
docker run -d --name cassandra --network betterbotz cassandra:3.11
docker run -d --name product --network betterbotz -e CASSANDRA_CONTACT_POINTS=cassandra ...   # "cassandra" resolves
```

**The Linux `host.docker.internal` issue (Phase 0 Level 2):** the repo’s `docker` Spring profile points services at `host.docker.internal:9042`, meaning “Cassandra on the host machine”. Docker Desktop on Mac and Windows defines that name automatically; Docker Engine on Linux does not. Two fixes:

1. Add the name yourself: `--add-host=host.docker.internal:host-gateway` (or `extra_hosts` in Compose).
2. Better: put Cassandra and the services on one Docker network and use the container name `cassandra`. This mirrors Kubernetes and ECS, where you address a Service by name, not “the host”.

**Storage**

| Type | Lives where | Survives container removal | Use |
| --- | --- | --- | --- |
| Writable layer | Inside the container | No | Nothing important |
| **Named volume** (`-v cassdata:/var/lib/cassandra`) | Managed by Docker under `/var/lib/docker/volumes` | Yes | Database data (Cassandra) |
| **Bind mount** (`-v ~/docker-volumes/node1:/var/lib/cassandra`) | A host folder you choose | Yes | Config files, source code during development |
| `tmpfs` | Memory | No | Secrets or scratch files that must never hit disk |

The repo’s `docker-compose.yaml` (3-node Cassandra) uses bind mounts under `~/docker-volumes/`. Our single `cassandra` container was started without `-v`, so Docker gave it an anonymous volume (the image declares `VOLUME /var/lib/cassandra`). `docker stop` keeps the data; `docker rm cassandra` orphans that volume, and a new container starts empty. A named volume (`-v cassdata:/var/lib/cassandra`) keeps data across re-creates. Bind mounts on Linux also bring file-ownership (UID) issues that named volumes avoid.

**Mapping forward:** a Docker volume becomes a Kubernetes PersistentVolumeClaim, and on AWS an EBS volume (one AZ) or EFS (shared).

## Compose, security, and the JVM in containers

**Docker Compose** describes several containers, their network, volumes and settings in one YAML file; `docker compose up -d` starts them all, `docker compose down` removes them. It’s the Level 2 deliverable. A sketch of `docker-compose.local.yml`:

```yaml
services:
  cassandra:
    image: cassandra:3.11
    environment: {CASSANDRA_DC: dc1, MAX_HEAP_SIZE: 1G, HEAP_NEWSIZE: 200M}
    volumes: [cassdata:/var/lib/cassandra]
    healthcheck:
      test: ["CMD-SHELL", "nodetool status | grep -q '^UN'"]
      interval: 15s
      retries: 20
  product:
    build: {context: ., dockerfile: microservice-spring-boot/Dockerfile.prod}
    environment:
      SPRING_CLOUD_KUBERNETES_ENABLED: "false"
      # Cassandra contact point = the service name "cassandra"; exact property names settled in Level 2
    depends_on: {cassandra: {condition: service_healthy}}
    ports: ["8083:8083"]
  # order and gateway follow the same pattern
volumes:
  cassdata:
```

`depends_on` with `service_healthy` waits for Cassandra’s health check, which replaces the `until nodetool status` loop in `local-env.sh`. Compose is for one machine; Kubernetes and ECS take over across many.

**Container security checklist**

| Risk | Control |
| --- | --- |
| Running as root | `USER 10001` in the Dockerfile; `runAsNonRoot` in Kubernetes |
| Too many kernel privileges | Never `--privileged`; drop Linux capabilities (`--cap-drop ALL`) |
| Writable filesystem | `--read-only` plus a `tmpfs` for `/tmp` |
| Vulnerable packages | Maintained base image, regular rebuilds, scanning (ECR, Trivy) |
| Secrets baked into layers | Pass at runtime (env vars, files, Secrets Manager); `docker history` reveals anything baked in |
| Unbounded resources | Memory and CPU limits (cgroups) on every container |
| Untrusted images | Pull from your own registry (ECR), pin digests, sign images |
| `docker.sock` exposure | Never mount it into application containers |

**The JVM in containers** (a favourite interview topic for Java engineers)

- Older JVMs read the *host’s* memory and CPU count, not the container’s limits, and picked heap sizes that got killed by the OOM killer. Java 10+ (and 8u191+) are container-aware by default (`UseContainerSupport`).
- Size the heap as a share of the container limit: `-XX:MaxRAMPercentage=75`. The other 25% covers metaspace, thread stacks, direct buffers and the Cassandra driver’s Netty pools.
- Exit code **137** = killed by the OOM killer (memory limit too low, or heap too large for it). Exit code **143** = stopped by `SIGTERM` (normal shutdown).
- Startup time matters for scaling: our services take tens of seconds (Spring plus Cassandra connections), hence the 120-second probe delay. Remedies: fewer dependencies (the 113 MB jar), class data sharing, Spring Boot 3 with AOT or CRaC later, or warm pools on EC2.
- CPU limits below one core slow JVM startup and garbage collection noticeably; start the Spring services with at least 1 vCPU and measure.

## VM vs container vs serverless, and the AWS mapping

|  | Virtual machine | Container | Serverless function |
| --- | --- | --- | --- |
| Isolation boundary | Hypervisor, own kernel | Namespaces + cgroups, shared kernel | Provider-managed (Firecracker microVM on Lambda) |
| Start time | Tens of seconds to minutes | Milliseconds (plus app startup: \~30 s for our JVMs) | Milliseconds to seconds (cold start) |
| Package | AMI / VM image (GBs) | OCI image (our jars: \~150–250 MB) | Zip or container image |
| You manage | OS, patching, runtime, app | Image and app; host OS unless using Fargate | Only code and configuration |
| Scaling unit | Instance | Container / task / pod | Request |
| Billing | Per instance-second, running or idle | Per node (EC2) or per task vCPU/GB-second (Fargate) | Per request + duration |
| Best for | Legacy apps, full OS control, Windows, licence-bound software | Microservices like ours, consistent environments, dense packing | Short event-driven work (max 15 minutes on Lambda) |

**AWS service for each layer**

| You want | AWS service | Roadmap phase |
| --- | --- | --- |
| Virtual machines | EC2 (Nitro), Auto Scaling groups, launch templates | Phase 1, Option A |
| Store images | Amazon ECR (scanning, lifecycle rules, immutable tags) | Phase 2 onward |
| Run containers, AWS-native | ECS on EC2 or on Fargate | Option B |
| Run containers, Kubernetes | EKS (nodes on EC2, Karpenter, or Fargate) | Option C |
| Run functions | Lambda (zip or container image) | Lambda labs, Step Functions workflow |
| Run a container from source with no infrastructure | App Runner | Not in the roadmap; good to know by name |

**How to choose, in one breath:** use a VM when you need the OS; containers when you want the same artifact everywhere and control over runtime and scaling; Fargate when you want containers without managing servers; Lambda when the work is short, spiky and event-driven. Our Spring Boot services are long-running and slow to start, which points to containers (ECS/EKS on Fargate or EC2) rather than Lambda.

## Labs on the laptop, interview questions, sources

Each lab takes 5–15 minutes on your Linux laptop and makes one concept concrete.

- [ ] **A container is a process:** `docker run -d --name n nginx`, then `ps -ef | grep nginx` on the host. The nginx process is visible from the host, with a host PID. Inside, `docker exec n ps -ef` shows it as PID 1.
- [ ] **Namespaces:** `docker exec n hostname` (container ID), `docker exec n cat /etc/os-release` (Debian, whatever your host is), `uname -r` inside and outside (same kernel).
- [ ] **cgroups and the OOM killer:** `docker run --rm --memory 64m eclipse-temurin:11-jre java -Xmx256m -XX:+AlwaysPreTouch -version`, then check `echo $?` (expect 137 or a JVM refusal). Repeat with `-XX:MaxRAMPercentage=75` and no `-Xmx`.
- [ ] **Layers and caching:** build the multi-stage Dockerfile twice; change one Java file and rebuild; watch which steps say `CACHED`. Then `docker history spring-boot-service:local` to see layer sizes.
- [ ] **Networking:** create a user-defined network, run two containers on it, and `ping` one from the other by name. Try the same on the default bridge and see it fail.
- [ ] **Volumes:** run Cassandra with `-v cassdata:/var/lib/cassandra`, add a product, `docker rm -f cassandra`, start it again with the same volume, and find the product still there.
- [ ] **Security:** run the new image and `docker exec <c> id` (expect uid 10001, not root); try `--read-only` and see what breaks.
- [ ] **Hypervisor check:** `lscpu | grep -i virtualization` and `egrep -c '(vmx|svm)' /proc/cpuinfo` show whether your CPU supports hardware virtualization (needed for KVM).

**Interview questions**

1. What’s the difference between a VM and a container? (Kernel, isolation boundary, start time, density.)
2. Which Linux features make containers possible? (Namespaces for visibility, cgroups for resources, union filesystems for images.)
3. Why is a Docker image built in layers, and how do you order a Dockerfile for fast builds?
4. Image vs container; tag vs digest; why not deploy `latest`?
5. How do two containers talk to each other, and why does `host.docker.internal` fail on Linux?
6. Volume vs bind mount vs writable layer: where should Cassandra’s data live?
7. Your Java container keeps restarting with exit code 137. What do you check? (Memory limit, heap settings, `MaxRAMPercentage`, native memory.)
8. How do you harden a container image? (Non-root, minimal base, no secrets, scanning, read-only, dropped capabilities.)
9. What are containerd, runc and the OCI, and why didn’t removing dockershim break Docker-built images?
10. How does Fargate isolate customers if containers share a kernel? (Each task runs in its own Firecracker microVM.)
11. When would you pick EC2, ECS on Fargate, EKS or Lambda for these three Spring Boot services?

**Sources**

- [Docker documentation: overview and architecture](https://docs.docker.com/get-started/docker-overview/)
- [Dockerfile best practices](https://docs.docker.com/build/building/best-practices/)
- [Docker networking](https://docs.docker.com/engine/network/) and [storage](https://docs.docker.com/engine/storage/)
- [Open Container Initiative](https://opencontainers.org/)
- [Linux namespaces man page](https://man7.org/linux/man-pages/man7/namespaces.7.html) and [cgroups man page](https://man7.org/linux/man-pages/man7/cgroups.7.html)
- [AWS Nitro System](https://aws.amazon.com/ec2/nitro/)
- [Firecracker](https://firecracker-microvm.github.io/)
