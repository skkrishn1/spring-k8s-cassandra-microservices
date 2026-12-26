# Microservices with Spring, Kubernetes, and Cassandra

This repository contains sample inventory microservices to demonstrate how to use Spring, Kubernetes and Cassandra together a single stack.

![Arch link](https://github.com/DataStax-Examples/spring-k8s-cassandra-microservices/blob/master/doc/pics/spring-k8s-cassandra-small.png?raw=true)

#### Contributors: 
- [Cedrick Lunven](https://github.com/clun) - twitter handdle [@clun](https://twitter.com/clunven)
- [Chris Splinter](https://github.com/csplinter)
- [Frank Moley](https://github.com/fpmoles) - twitter handle [@fpmoles](https://twitter.com/fpmoles)
- [Suresh Kumar](https://github.com/skkrishn1) - maintainer of this fork; AWS architect roadmap, local run fixes and docs
- Claude (Anthropic) - AI pair programmer: troubleshooting, local run scripts and documentation

#### Modules:
- [`microservice-spring-boot`](microservice-spring-boot): Service for Products
   - **Persistence Layer** : uses Cassandra Java driver's `CqlSession` directly for queries to products table
   - **Exposition Layer** : uses `spring-web`  `@Controller`
- [`microservice-spring-data`](microservice-spring-data): Service for Orders
  - **Persistence Layer** : uses Spring Data Cassandra for data access to orders table
  - **Exposition Layer** : uses Spring Data REST for API generation
- [`gateway-service`](gateway-service): Spring Cloud Gateway to route to the microservices

## AWS Architect Roadmap (work in progress)

This fork is being used for a hands-on AWS Solutions Architect learning programme: taking these services
from a laptop to a production-style platform on AWS (EC2 Auto Scaling, ECS Fargate, EKS), with Terraform,
GitHub Actions, Spinnaker and Cassandra / Amazon Keyspaces.

| Doc | What's in it |
| --- | --- |
| [docs/aws-roadmap/ROADMAP.md](docs/aws-roadmap/ROADMAP.md) | The full 8-phase plan: execution checklists, local test checklist, study plan |
| [docs/aws-roadmap/learning/CONTAINERS_AND_DOCKER.md](docs/aws-roadmap/learning/CONTAINERS_AND_DOCKER.md) | Virtualization, containers and Docker foundations (before Kubernetes) |
| [docs/aws-roadmap/learning/KUBERNETES_CONCEPTS.md](docs/aws-roadmap/learning/KUBERNETES_CONCEPTS.md) | Kubernetes concepts explained with this repo's `deploy/` manifests |
| [docs/aws-roadmap/PROGRESS.md](docs/aws-roadmap/PROGRESS.md) | Phase-by-phase status, what's done, next steps |
| [docs/aws-roadmap/TROUBLESHOOTING.md](docs/aws-roadmap/TROUBLESHOOTING.md) | Every issue hit, with exact errors, root causes and fixes |

**Current status:** Phase 0 (run locally), **Level 1 complete**: all three services run as plain Java processes
against Cassandra in Docker, tested end to end through the gateway. Level 2 (everything in containers) and
Level 3 (local Kubernetes on Kind) are next.

### What changed from the original DataStax example

| Change | Why |
| --- | --- |
| Cassandra Java driver `4.8.0` → `4.14.1`, `native-protocol` `1.4.11` → `1.5.1` (root `pom.xml`) | Spring Boot 2.7's Cassandra auto-configuration needs Typesafe Config 1.4.x; driver 4.8.0 brought 1.3.4 and crashed at startup with `NoSuchMethodError` |
| `scripts/local-env.sh` added | One command (`run-all`) starts Cassandra and all three services locally, with health checks and log files |
| `mvnw` marked executable in Git | `./mvnw` failed with `Permission denied` on Linux and macOS |
| `logs/` added to `.gitignore` | Local run logs stay out of Git |
| Earlier upgrades already in this fork | Spring Boot 2.7.14, Spring Cloud 2021.0.9, SpringDoc 1.7.0, DTOs with validation and Problem+JSON errors, `X-Trace-Id` filter |

### How the local run works (important)

The services were written to run **only inside Kubernetes**. Each one includes Spring Cloud Kubernetes, which at
startup looks up its namespace and reads its settings from a Kubernetes ConfigMap. Outside a cluster that lookup
fails (`NamespaceResolutionFailedException: unresolved namespace`).

For local runs we therefore:

- **Turn Spring Cloud Kubernetes off** with environment variables (no code change; Kubernetes deployments are unaffected):
  `SPRING_CLOUD_KUBERNETES_ENABLED`, `..._CONFIG_ENABLED`, `..._SECRETS_ENABLED`, `..._DISCOVERY_ENABLED` = `false`,
  and `SPRING_MAIN_CLOUDPLATFORM=NONE`.
- **Pass the gateway routes on the command line.** The Spring Cloud Gateway itself still runs normally; only its
  route definitions, which normally come from `deploy/gateway/gateway-configmap.yml`, are supplied as arguments
  pointing at `localhost:8083` (products) and `localhost:8081` (orders).
- **Pass order-service its Cassandra contact point** (`localhost:9042`, datacenter `dc1`).
- **Run the jars on Java 11.** A transitive dependency bundles Groovy 2.5.7, which crashes on Java 17
  (`GroovyBugError`). Building with JDK 17 is fine; running needs 11 until the planned Spring Boot 3 / Java 17 upgrade.

`scripts/local-env.sh` does all of this for you. A later phase replaces it with `local` and `aws` Spring profiles.

### Prerequisites

| Tool | Version | Notes |
| --- | --- | --- |
| JDK | **11** to run the services (17 is fine for building) | Linux: `sudo apt install openjdk-11-jdk`; Windows/macOS: [Eclipse Temurin 11](https://adoptium.net/temurin/releases/?version=11) |
| Docker | Docker Engine or Docker Desktop | Runs Cassandra 3.11 locally |
| Git | any recent | Windows: Git for Windows (includes Git Bash) |
| curl | any | For the tests (built into Windows 10+ as `curl.exe`) |
| Maven | not needed | The repo includes the Maven wrapper (`mvnw` / `mvnw.cmd`) |
| RAM | about 4 GB free | Cassandra (heap capped at 1 GB) plus three JVMs |
| kind + kubectl | optional | Only for the upcoming local Kubernetes run (Level 3) |

### Run locally on Linux or macOS (tested on Pop!_OS 22.04 with zsh)

```bash
git clone https://github.com/skkrishn1/spring-k8s-cassandra-microservices.git
cd spring-k8s-cassandra-microservices

./mvnw clean package -DskipTests     # always "clean" after changing dependencies

source scripts/local-env.sh          # SOURCE it (don't execute it); works in bash and zsh
run-all                              # Cassandra, then product + order services, then gateway; waits for health
smoke-test                           # health checks, add a product and search for it through the gateway
```

If your JDK 11 is not at `/usr/lib/jvm/java-11-openjdk-amd64`, set `J11` **before** sourcing the script:
`export J11=/path/to/jdk-11/bin/java` (on macOS: `export J11=$(/usr/libexec/java_home -v 11)/bin/java`).

| Command | What it does |
| --- | --- |
| `run-all` | Starts Cassandra and all three services in the background, logs to `logs/*.log`, waits for each `/actuator/health`; prints the log tail if a service crashes |
| `svc-status` | Health of each service and Cassandra |
| `smoke-test` | Health checks plus a product add and search through the gateway |
| `stop-all` / `stop-all --cass` | Stop the services (and Cassandra; its data is kept) |
| `cass-start`, `run-product`, `run-order`, `run-gateway` | Start one piece in the foreground (one terminal each) for debugging |
| `tail -f logs/order.log` | Follow a service's log |

### Run locally on Windows (PowerShell, not yet tested)

These steps mirror the Linux script but have **not been tested on Windows yet**. `scripts/local-env.sh` does not
run in PowerShell, so the commands are written out. Install Temurin 11, Docker Desktop and Git for Windows first.

```powershell
git clone https://github.com/skkrishn1/spring-k8s-cassandra-microservices.git
cd spring-k8s-cassandra-microservices
.\mvnw.cmd clean package -DskipTests

# 1. Cassandra (wait until "nodetool status" shows a line starting with UN)
docker run -d --name cassandra -p 9042:9042 `
  -e CASSANDRA_DC=dc1 -e CASSANDRA_ENDPOINT_SNITCH=GossipingPropertyFileSnitch `
  -e MAX_HEAP_SIZE=1G -e HEAP_NEWSIZE=200M cassandra:3.11
docker exec cassandra nodetool status

# 2. Environment for this PowerShell session (adjust the JDK 11 path to your install)
$J11 = "C:\Program Files\Eclipse Adoptium\jdk-11.0.25.9-hotspot\bin\java.exe"
$env:SPRING_CLOUD_KUBERNETES_ENABLED = "false"
$env:SPRING_CLOUD_KUBERNETES_CONFIG_ENABLED = "false"
$env:SPRING_CLOUD_KUBERNETES_SECRETS_ENABLED = "false"
$env:SPRING_CLOUD_KUBERNETES_DISCOVERY_ENABLED = "false"
$env:SPRING_MAIN_CLOUDPLATFORM = "NONE"

# 3. Start each service in its own window (they inherit the variables above)
Start-Process $J11 "-jar microservice-spring-boot\target\microservice-spring-boot-1.0-SNAPSHOT.jar"
Start-Process $J11 ("-jar microservice-spring-data\target\microservice-spring-data-1.0-SNAPSHOT.jar " +
  "--spring.data.cassandra.contact-points=localhost --spring.data.cassandra.port=9042 " +
  "--spring.data.cassandra.local-datacenter=dc1 --spring.data.cassandra.schema-action=create-if-not-exists")
Start-Process $J11 ("-jar gateway-service\target\gateway-service-1.0-SNAPSHOT.jar " +
  "--spring.cloud.gateway.routes[0].id=products --spring.cloud.gateway.routes[0].uri=http://localhost:8083 " +
  "--spring.cloud.gateway.routes[0].predicates[0]=Path=/api/products/** " +
  "--spring.cloud.gateway.routes[1].id=orders --spring.cloud.gateway.routes[1].uri=http://localhost:8081 " +
  "--spring.cloud.gateway.routes[1].predicates[0]=Path=/api/orders/**")

# 4. Test (curl.exe, not the PowerShell curl alias)
curl.exe localhost:8085/actuator/health
curl.exe -i -X POST localhost:8080/api/products/add -H "Content-Type: application/json" `
  -d '{\"name\":\"mobile\",\"id\":\"123e4567-e89b-12d3-a456-556642440000\",\"description\":\"iPhone\",\"price\":\"500.00\"}'
curl.exe -i localhost:8080/api/products/search/mobile
```

Alternatives on Windows: run `scripts/local-env.sh` unchanged inside **WSL2** (Ubuntu), or in **Git Bash**
(set `J11` to your JDK 11's `java.exe` first). To stop the services, close their windows or run
`Get-Process java | Stop-Process`; stop Cassandra with `docker stop cassandra`.

### Test the endpoints

All calls go through the gateway on **8080**. Swagger UI for products: http://localhost:8083/swagger-ui.html

| Check | Command | Expect |
| --- | --- | --- |
| Health | `curl localhost:8084/actuator/health` (also 8082, 8085) | `{"status":"UP"}` |
| Add product | `curl -i -X POST localhost:8080/api/products/add -H 'Content-Type: application/json' -d '{"name":"mobile","id":"123e4567-e89b-12d3-a456-556642440000","description":"iPhone","price":"500.00"}'` | `201 Created`, `X-Trace-Id` header |
| Search products | `curl -i localhost:8080/api/products/search/mobile` | `200 OK` with the product |
| Validation | `curl -i -X POST localhost:8080/api/products/add -H 'Content-Type: application/json' -d '{"name":""}'` | `400` Problem+JSON |
| Not found | `curl -i localhost:8080/api/products/search/mobile/00000000-0000-0000-0000-000000000000` | `404` Problem+JSON |
| Add order | `curl -i -X POST localhost:8080/api/orders/add -H 'Content-Type: application/json' -d '{"key":{"orderId":"123e4567-e89b-12d3-a456-556642440000","productId":"123e4567-e89b-12d3-a456-556642440000"},"productName":"iPhone","productPrice":"500.00","productQuantity":1,"addedToOrderTimestamp":"2026-12-25T11:21:59.001Z"}'` | `200 OK` |
| Search order | `curl "localhost:8080/api/orders/search/order-by-id?orderId=123e4567-e89b-12d3-a456-556642440000"` | The order |
| Inspect Cassandra | `docker exec -it cassandra cqlsh -e "DESCRIBE TABLE betterbotz.products; SELECT * FROM betterbotz.products;"` | Schema and rows |

### Local Kubernetes on Kind (coming next)

Level 3 of Phase 0 will run the `deploy/` manifests on a local [kind](https://kind.sigs.k8s.io/) cluster as a
preview of the EKS option. It is **not done yet**; the steps will be added here once tested. Expected changes:
build images on `eclipse-temurin:11-jre` (the current `openjdk:11.0.7-jre-slim-buster` base is deprecated), load
them with `kind load docker-image`, and replace the 2020 Cassandra operator manifest with a current operator or a
single-node StatefulSet. With Spring Cloud Kubernetes left **on** inside the cluster, the ConfigMaps and gateway
routes in `deploy/` work as designed.

## Original DataStax guide (Kubernetes on minikube)

The sections below are the original DataStax instructions. They still describe the architecture well, but some
steps are dated (minikube, the 2020 Cassandra operator manifest, the deprecated base image). For running
locally, use the steps above.

## 1. Objectives

Show a working set of microservices illustrating how to build Spring microservices with Kubernetes and Cassandra.
This repo leverages Spring modules:
- `spring-data`
- `spring-boot`
- `spring-data-rest`
- `spring-web`
- `spring-cloud-kubernetes`
- `spring-cloud-gateway`

## 2. How this Works

The primary mode of deployment is on a local Kubernetes cluster, though each service can be run standalone or in Docker.

The purpose is to show the many utilities of Spring in Kubernetes with Cassandra as the backing storage tier.

The business domain is an inventory / ecommerce application.

## 3. Setup and Running

### 3.a - Prerequisites
The prerequisites required for this application to run
* Docker
* Kubernetes
* JDK 11+
* Maven

### 3.b - Setup
Clone the current repository
```
git clone https://github.com/DataStax-Examples/spring-k8s-cassandra-microservices.git
```

Start minikube
```
# use docker as the virtualization driver
minikube start --driver=docker --extra-config=apiserver.authorization-mode=RBAC,Node

# tell minikube to use local docker registry
eval `minikube docker-env`
```

Build the services
```
# from the spring-k8s-cassandra-microservices directory
mvn package
```

Build the docker images
```
cd microservice-spring-boot; docker build -t <your-docker-username>/spring-boot-service:1.0.0-SNAPSHOT .
cd microservice-spring-data; docker build -t <your-docker-username>/spring-data-service:1.0.0-SNAPSHOT .
cd gateway-service; docker build -t <your-docker-username>/gateway-service:1.0.0-SNAPSHOT .
```

Alter deployment.yml files with your docker username
```
# replace image name in deploy/spring-boot/spring-boot-deployment.yml
# replace image name in deploy/spring-data/spring-data-deployment.yml
# replace image name in deploy/gateway/gateway-deployment.yml
```

Create namespaces
```
kubectl create ns cass-operator
kubectl create ns spring-boot-service
kubectl create ns spring-data-service
kubectl create ns gateway-service
```

### 3.c - Setup DataStax Astra or Cassandra Kubernetes Operator
#### DataStax Astra
Create a free tier database in [DataStax Astra](https://astra.datastax.com/) with keyspace name `betterbotz`

Download the secure connect bundle from the Astra UI ([docs](https://docs.datastax.com/en/astra/aws/doc/dscloud/astra/dscloudObtainingCredentials.html))

Create secrets for the Astra username/password and secure connect bundle
```
DB_USER=<astra-db-user>
DB_PASSWORD=<astra-db-password>
SECURE_CONNECT_BUNDLE_PATH=<path-to-secure-connect-bundle>
```

```
kubectl -n spring-boot-service create secret generic db-secret --from-literal=username=$DB_USER --from-literal=password=$DB_PASSWORD
kubectl -n spring-boot-service create secret generic astracreds --from-file=secure-connect-bundle=$SECURE_CONNECT_BUNDLE_PATH
```

```
kubectl -n spring-data-service create secret generic db-secret --from-literal=username=$DB_USER --from-literal=password=$DB_PASSWORD
kubectl -n spring-data-service create secret generic astracreds --from-file=secure-connect-bundle=$SECURE_CONNECT_BUNDLE_PATH
```

Change Spring Boot [ConfigMap](deploy/spring-boot/spring-boot-service-configmap.yml) to use secure connect bundle
```
apiVersion: v1
kind: ConfigMap
metadata:
  name: spring-boot-service
data:
  application.yml: |-
    astra.secure-connect-bundle: /app/astra/creds
```

Change Spring Data [ConfigMap](deploy/spring-data/spring-data-service-configmap.yml) to use secure connect bundle
```
apiVersion: v1
kind: ConfigMap
metadata:
  name: spring-data-service
data:
  application.yml: |-
    astra.secure-connect-bundle: /app/astra/creds
```

Uncomment the following lines in [Spring Boot Deployment.yml](deploy/spring-boot/spring-boot-deployment.yml) and [Spring Data Deployment.yml](deploy/spring-data/spring-data-deployment.yml)
```
volumes:
  - name: astravol
    secret:
      secretName: astracreds
      items:
        - key: secure-connect-bundle
          path: creds
...
volumeMounts:
  - name: astravol
    mountPath: "/app/astra"
    readOnly: true
```

You're ready to go!

#### Cassandra Kubernetes Operator
Start the Cassandra operator
```
# create the storage class for the database
kubectl -n cass-operator apply -f deploy/storage-class.yml

# apply the operator manifest
kubectl -n cass-operator apply -f https://raw.githubusercontent.com/DataStax-Academy/kubernetes-workshop-online/master/1-cassandra/11-install-cass-operator-v1.1.yaml

# start a single C* 4.0 node
kubectl -n cass-operator apply -f deploy/cassandra-4.0.0-1node.yml
```

Create the Kubernetes Secrets for database username and password
```
# get the username and password from the secret
DB_USER=$(kubectl -n cass-operator get secret cluster1-superuser -o yaml | grep username | cut -d " " -f 4 | base64 -d)
DB_PASSWORD=$(kubectl -n cass-operator get secret cluster1-superuser -o yaml | grep password | cut -d " " -f 4 | base64 -d)

# create k8s secrets for the services (skip cmd for Spring Boot service if using Astra)
kubectl -n spring-boot-service create secret generic db-secret --from-literal=username=$DB_USER --from-literal=password=$DB_PASSWORD
kubectl -n spring-data-service create secret generic db-secret --from-literal=username=$DB_USER --from-literal=password=$DB_PASSWORD
```

### Running
Start the services
```
# from the spring-k8s-cassandra-microservices directory
kubectl -n spring-boot-service apply -f deploy/spring-boot
kubectl -n spring-data-service apply -f deploy/spring-data
kubectl -n gateway-service apply -f deploy/gateway
```

Expose the Gateway endpoint
```
# get the gateway-service pod
GATEWAY_POD=$(kubectl -n gateway-service get pods | tail -n 1 | cut -f 1 -d ' ')

# forward the port
kubectl -n gateway-service port-forward $GATEWAY_POD 8080:8080
```

Optionally expose the Spring Boot service endpoints (useful for testing)
```
# get the spring-boot-service pod
BOOT_SERVICE_POD=$(kubectl -n spring-boot-service get pods | tail -n 1 | cut -f 1 -d ' ')

# forward the port
kubectl -n spring-boot-service port-forward $BOOT_SERVICE_POD 8083:8083
```

Optionally expose the Spring Data service endpoints (useful for testing)
```
# get the spring-data-service pod
DATA_SERVICE_POD=$(kubectl -n spring-data-service get pods | tail -n 1 | cut -f 1 -d ' ')

# forward the port
kubectl -n spring-data-service port-forward $DATA_SERVICE_POD 8081:8081
```

#### Gateway Service endpoints

The Spring Cloud Gateway is running on port 8080 and forwards requests
to the Spring Boot and Spring Data endpoints below. To test that this is
working, you can replace the URLs below with `localhost:8080` with the same
curl commands.

#### Spring Boot service endpoints

Explore the endpoints with Swagger (only works if endpoints exposed above): http://localhost:8083/swagger-ui.html

![Swagger Spring Boot](https://github.com/DataStax-Examples/spring-k8s-cassandra-microservices/blob/master/doc/pics/swagger-spring-boot-service.png?raw=true)

Add products
```
curl -X POST -H "Content-Type: application/json" -d '{"name": "mobile", "id":"123e4567-e89b-12d3-a456-556642440000", "description":"iPhone", "price":"500.00"}' http://localhost:8083/api/products/add
curl -X POST -H "Content-Type: application/json" -d '{"name": "mobile", "id":"123e4567-e89b-12d3-a456-556642440001", "description":"Android", "price":"600.00"}' http://localhost:8083/api/products/add
```

Get products with name = mobile
```
curl http://localhost:8083/api/products/search/mobile
```

Get products with name = mobile and id = 123e4567-e89b-12d3-a456-556642440001
```
curl http://localhost:8083/api/products/search/mobile/123e4567-e89b-12d3-a456-556642440001
```

Delete product with name = mobile and id = 123e4567-e89b-12d3-a456-556642440001
```
curl -X DELETE http://localhost:8083/api/products/delete/mobile/123e4567-e89b-12d3-a456-556642440001
```

#### Spring Data service endpoints
Add orders
```
curl -H "Content-Type: application/json" -d '{"key": {"orderId":"123e4567-e89b-12d3-a456-556642440000", "productId":"123e4567-e89b-12d3-a456-556642440000"}, "productName":"iPhone", "productPrice":"500.00", "productQuantity":1, "addedToOrderTimestamp": "2020-04-12T11:21:59.001+0000"}' http://localhost:8081/api/orders/add
curl -H "Content-Type: application/json" -d '{"key": {"orderId":"123e4567-e89b-12d3-a456-556642440000", "productId":"123e4567-e89b-12d3-a456-556642440001"}, "productName":"Android", "productPrice":"600.00", "productQuantity":1, "addedToOrderTimestamp": "2020-04-12T11:22:59.001+0000"}' http://localhost:8081/api/orders/add
```
Get orders with order_id = 123e4567-e89b-12d3-a456-556642440000
```
curl http://localhost:8081/api/orders/search/order-by-id?orderId=123e4567-e89b-12d3-a456-556642440000
```
Get order with order_id = 123e4567-e89b-12d3-a456-556642440000 and product_id = 123e4567-e89b-12d3-a456-556642440000
```
curl "http://localhost:8081/api/orders/search/order-by-product-id?orderId=123e4567-e89b-12d3-a456-556642440000&productId=123e4567-e89b-12d3-a456-556642440000"
```
Get only the product name and price of order_id = 123e4567-e89b-12d3-a456-556642440000
```
curl http://localhost:8081/api/orders/search/name-and-price-only?orderId=123e4567-e89b-12d3-a456-556642440000
```
Shows how to use a projection with Spring Data REST
```
curl "http://localhost:8081/api/orders/search/name-and-price-only?orderId=123e4567-e89b-12d3-a456-556642440000&projection=product-name-and-price"
```

Delete order with order_id = 123e4567-e89b-12d3-a456-556642440000 and product_id = 123e4567-e89b-12d3-a456-556642440000
```
curl -X DELETE "http://localhost:8081/api/orders/delete/product-from-order?orderId=123e4567-e89b-12d3-a456-556642440000&productId=123e4567-e89b-12d3-a456-556642440000"
```

Delete order with order_id = 123e4567-e89b-12d3-a456-556642440000
```
curl -X DELETE "http://localhost:8081/api/orders/delete/order?orderId=123e4567-e89b-12d3-a456-556642440000"
```
