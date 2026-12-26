# Kubernetes Concepts for the Roadmap, with This Repo’s Manifests

_Last updated: 25 Dec 2026. Part of the [AWS architect roadmap](../ROADMAP.md)._

Kubernetes is the platform this repo was built for. Every concept below appears in its `deploy/` folder, which you will run on a local **Kind** cluster in Phase 0 Level 3 and on **Amazon EKS** in Phase 5 (Option C). Learn each concept from the repo’s own manifest first, then try it in the lab at the end.

**Reading order:** architecture and the API → the request diagram → workloads → config and RBAC → networking → storage → tools → the Kind vs EKS table → labs.

| Concept | Where it is in this repo |
| --- | --- |
| Deployment, Pod, probes | `deploy/*/spring-*-deployment.yml`, `deploy/gateway/gateway-deployment.yml` |
| Service (NodePort) | `deploy/*/spring-*-service.yml`, `deploy/gateway/gateway-service.yml` |
| ConfigMap | `deploy/*/spring-*-configmap.yml`, `deploy/gateway/gateway-configmap.yml` (the gateway routes) |
| Secret | `db-secret`, created with `kubectl create secret` (README) |
| ServiceAccount, Role, RoleBinding | `deploy/*/*-rbac.yml` |
| Ingress | `deploy/ingress.yml` |
| StorageClass, PVC, operator | `deploy/storage-class.yml`, `deploy/cassandra-4.0.0-1node.yml` |
| Namespaces | one per service: `spring-boot-service`, `spring-data-service`, `gateway-service`, `cass-operator` |

## Cluster architecture and the Kubernetes API

Kubernetes is a database of desired state plus controllers that make reality match it. You never start a container yourself; you tell the **API server** what you want, and the cluster keeps it true.

| Part | Runs on | Job |
| --- | --- | --- |
| **API server** (`kube-apiserver`) | Control plane | The single front door. Every `kubectl` command, controller and pod talks to it over HTTPS (REST). |
| **etcd** | Control plane | Key-value store holding every object: the cluster’s source of truth. |
| **Scheduler** | Control plane | Picks a node for each new pod, based on CPU and memory requests, affinity and taints. |
| **Controller manager** | Control plane | Control loops: “Deployment wants 2 replicas, 1 exists, create 1 more.” |
| **kubelet** | Every worker node | Starts the node’s containers, runs their probes, reports status. |
| **Container runtime** (containerd) | Every worker node | Actually runs the containers. |
| **kube-proxy** + CNI plugin | Every worker node | Pod networking and the virtual IPs behind Services. |

**The Kubernetes API** is a REST API of *objects*. Each manifest names its `apiVersion`, `kind`, `metadata` (name, namespace, labels) and `spec` (what you want); the cluster fills in `status` (what is). Useful commands:

```bash
kubectl api-resources                    # every kind of object this cluster knows
kubectl explain deployment.spec.template # the API docs for any field
kubectl get deploy -A -o wide            # list objects in all namespaces
kubectl describe pod <name> -n <ns>      # status + events: the first place to look when something fails
kubectl get pod <name> -o yaml           # the full object, spec AND status
```

**Labels and selectors** tie everything together. The repo’s Deployment labels its pods `app: spring-boot-service`; the Service finds them with `selector: app: spring-boot-service`. A typo there and the Service routes to nothing.

**Why the API matters to this repo:** Spring Cloud Kubernetes *is an API client*. At startup each service calls the API server to read its ConfigMap and Secrets. That’s why it failed on your laptop (no API server) and why it needs RBAC permissions inside the cluster.

**Known issue:** `deploy/ingress.yml` uses `apiVersion: extensions/v1beta1`, which Kubernetes removed in 1.22. On Kind or EKS it must become `networking.k8s.io/v1` (rewrite shown in the Networking section).

## How a request flows through the cluster

![Request path on Kubernetes: client, Ingress, gateway, product and order services, Cassandra, API server](images/k8s-request-flow.png)

Client · curl, browser\
Ingress + controller · nginx (Kind) / ALB (EKS)\
namespace gateway-service · gateway Service · port 80 to 8080 · gateway pod · routes: ConfigMap

Pods never call each other by IP: each hop goes to a Service, found by its DNS name, which load-balances to the pods behind it. On EKS the Ingress becomes an ALB; the rest of the picture is unchanged.

## Workloads: Pod, Deployment, StatefulSet, probes, namespaces

| Object | What it is | In this repo |
| --- | --- | --- |
| **Pod** | The smallest unit: one or more containers sharing an IP and volumes. Pods are disposable; they get new IPs when recreated. | Each service runs as one pod (one container each) |
| **ReplicaSet** | Keeps N identical pods running. You rarely touch it directly. | Created by each Deployment |
| **Deployment** | Manages ReplicaSets: replica count, rolling updates, rollback. For stateless apps. | All three services (`kind: Deployment`) |
| **StatefulSet** | Like a Deployment, but each pod keeps a stable name (`cassandra-0`) and its own disk. For databases. | Cassandra (created by the operator) |
| **DaemonSet** | One pod per node (log agents, CNI). | Not used here |
| **Job / CronJob** | Run to completion, once or on a schedule. | Not used here (a schema-migration Job is a later improvement) |
| **Namespace** | A folder for objects; names, RBAC and quotas are scoped to it. | One per service + `cass-operator` |

**Probes** (from `spring-boot-deployment.yml`): the kubelet calls `/actuator/health` on the `actuator` port (8084).

- **Liveness probe** fails → kubelet **restarts** the container. Here it waits `initialDelaySeconds: 120` first, because a JVM plus a Cassandra connection is slow to start.
- **Readiness probe** fails → the pod is **removed from the Service’s endpoints** (no traffic), but not restarted. This is what protects users during startup and rolling updates.
- **Startup probe** (not in the repo yet) is the modern way to handle slow starts: liveness checks begin only after it passes, so a long `initialDelaySeconds` isn’t needed.

**Resources (missing from the repo):** no `resources.requests` or `limits` are set. Without requests the scheduler can’t place pods sensibly and the HPA can’t scale on CPU. Adding `requests: {cpu: 250m, memory: 512Mi}` and a memory limit is part of the EKS phase.

**`imagePullPolicy: Never`:** the manifests expect images already inside the node (minikube’s Docker daemon). On Kind you load them with `kind load docker-image`; on EKS they come from ECR, so it becomes `IfNotPresent`.

**Deployment strategy:** rolling update by default (`maxSurge 25%`, `maxUnavailable 25%`): new pods come up and pass readiness before old ones are removed. `kubectl rollout status`, `rollout history` and `rollout undo` manage it.

## Config: ConfigMap, Secret, ServiceAccount and RBAC

**ConfigMap** holds non-secret settings as key-value pairs or whole files. The repo puts each service’s `application.yml` inside one, for example `deploy/spring-boot/spring-boot-service-configmap.yml` sets `cassandra.contact-points: cluster1-dc1-service.cass-operator`. The gateway’s routes live in `deploy/gateway/gateway-configmap.yml`. That’s why we had to pass them as arguments locally.

**Secret** holds credentials (base64-encoded, not encrypted by default). The deployment injects `db-secret` as environment variables:

```yaml
- name: DB_PASSWORD
  valueFrom:
    secretKeyRef:
      name: db-secret
      key: password
```

On EKS, turn on envelope encryption with KMS, or keep the secret in AWS Secrets Manager and sync it in (External Secrets Operator or the Secrets Store CSI driver).

**Three ways an app reads config:**

| Method | How | Reload without restart? |
| --- | --- | --- |
| Environment variables (`env`, `envFrom`) | Set when the container starts | No |
| Mounted as files (`volumes: configMap`) | Files under a path; kubelet refreshes them | Files update, the app must re-read |
| **API call** (Spring Cloud Kubernetes, this repo) | App reads the ConfigMap from the API server, and can watch it | Yes: `reload.enabled: true, mode: event` in `application.yml` |

**ServiceAccount** is a pod’s identity when it calls the API server. Every pod gets the namespace’s `default` account unless told otherwise.

**RBAC** decides what that identity may do. `deploy/spring-boot/spring-boot-rbac.yml` contains:

- a **Role** allowing `get`, `list`, `watch` on `configmaps`, `secrets`, `pods`, `services`, `endpoints`, `namespaces` in that namespace;
- a **RoleBinding** granting that Role to the `default` ServiceAccount.

Without it, Spring Cloud Kubernetes gets `403 Forbidden` from the API server. Role and RoleBinding are namespaced; ClusterRole and ClusterRoleBinding apply cluster-wide.

**Security review of the repo’s RBAC:** it grants `secrets` read to the `default` account, so any other pod in the namespace inherits it. Better: a dedicated ServiceAccount per service (`serviceAccountName: spring-boot-service`), and no `secrets` permission if secrets arrive as environment variables. That’s a good least-privilege interview point.

**On AWS (EKS):** pods that call AWS services (S3, Secrets Manager, DynamoDB) get AWS credentials through **EKS Pod Identity** (or the older IRSA): an IAM role mapped to a ServiceAccount. Kubernetes RBAC controls the Kubernetes API; IAM controls AWS APIs.

## Networking: Service, DNS, Ingress, egress, NetworkPolicy

Every pod gets its own IP, and any pod can reach any other by default. Pod IPs change, so you never call a pod directly; you call a **Service**.

**Service types**

| Type | Reachable from | Typical use | In this repo |
| --- | --- | --- | --- |
| `ClusterIP` (default) | Inside the cluster only, on a stable virtual IP | Service-to-service calls | Should be this for product and order services |
| `NodePort` | Every node’s IP on a port 30000–32767 | Quick local access | All three services use it today |
| `LoadBalancer` | The internet, through a cloud load balancer (an NLB on EKS) | Exposing one service | Option for the gateway on EKS |
| `ExternalName` | DNS alias to something outside | Pointing at RDS, Keyspaces | Keyspaces later |

`spring-boot-service.yml` maps `port: 80` to `targetPort: http` (container port 8083). That’s why the gateway’s route URI ends in `:80`.

**Cluster DNS (CoreDNS):** every Service gets a name `<service>.<namespace>.svc.cluster.local`. The gateway routes to `http://spring-boot-service.spring-boot-service.svc.cluster.local:80`, and the product ConfigMap reaches Cassandra at `cluster1-dc1-service.cass-operator`. Within the same namespace the short name (`spring-boot-service`) is enough.

**Ingress** = HTTP routing rules (host and path → Service) for traffic coming *into* the cluster. An Ingress object does nothing on its own: an **Ingress controller** (ingress-nginx locally, the **AWS Load Balancer Controller** on EKS, which creates an ALB) reads it and does the routing. The repo’s `deploy/ingress.yml` needs updating to the current API:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gateway
  namespace: gateway-service
spec:
  ingressClassName: nginx            # on EKS: alb
  rules:
    - http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service:
                name: gateway-service
                port:
                  number: 80
```

The design choice: the repo already has a gateway (Spring Cloud Gateway), so the Ingress should send everything to the **gateway**, which then routes to products and orders. The old ingress bypassed the gateway, which skips its filters and future auth.

**Gateway API** is the newer successor to Ingress (`Gateway` + `HTTPRoute` objects). Worth knowing by name; Ingress is still what most clusters run.

**Egress** = traffic going *out* of a pod: to Cassandra, other services, or the internet. By default everything is allowed. On EKS, egress to the internet from private subnets goes through a NAT gateway; to AWS services, through VPC endpoints.

**NetworkPolicy** = a firewall for pods, by label, for ingress *and* egress. Example: only the gateway may call product-service.

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-gateway-only
  namespace: spring-boot-service
spec:
  podSelector:
    matchLabels: {app: spring-boot-service}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: gateway-service}
      ports:
        - port: 8083
```

Policies only work if the CNI plugin enforces them. Kind’s default CNI (kindnet) supports NetworkPolicy in recent releases; Calico or Cilium are the common choices elsewhere, and on EKS the VPC CNI can enforce them when network policy support is turned on.

## Storage: volumes, PV, PVC, StorageClass, Cassandra

A container’s own filesystem disappears when it restarts. Anything that must survive goes on a **volume**.

| Volume kind | Lives as long as | Use | In this repo |
| --- | --- | --- | --- |
| `emptyDir` | The pod | Scratch space, caches, sharing files between containers in a pod | Not used |
| `configMap` / `secret` | The object | Config files, certificates | The commented-out Astra bundle (`astravol`) mounts a Secret as a file |
| `hostPath` | The node | Local testing only (ties the pod to one node) | minikube’s provisioner uses it underneath |
| **PersistentVolumeClaim** | Independent of the pod | Databases, anything durable | Cassandra’s data |

**The three storage objects:**

- **PersistentVolume (PV):** a real piece of storage (an EBS volume on AWS, a folder on Kind).
- **PersistentVolumeClaim (PVC):** a pod’s request: “I need 5 GiB, ReadWriteOnce.” Kubernetes binds it to a PV.
- **StorageClass:** how to create PVs on demand (*dynamic provisioning*). The repo’s `deploy/storage-class.yml` defines `server-storage` with `provisioner: k8s.io/minikube-hostpath`. That provisioner exists only on minikube.

**Access modes:** `ReadWriteOnce` (one node, like EBS) is what databases use; `ReadWriteMany` (many nodes, like EFS) is for shared files.

**Reclaim policy:** `Delete` (the repo’s choice) removes the disk when the PVC is deleted, which is fine for a lab. Production databases use `Retain`.

**`volumeBindingMode: Immediate` vs `WaitForFirstConsumer`:** on multi-AZ EKS use `WaitForFirstConsumer`, so the EBS volume is created in the same AZ as the pod that will use it. `Immediate` can put the disk in one AZ and the pod in another, and the pod never starts. That’s a classic EKS bug.

**Cassandra in this repo:** `deploy/cassandra-4.0.0-1node.yml` is not a plain StatefulSet. It’s a `CassandraDatacenter` *custom resource*, read by an **operator** (DataStax cass-operator), which creates the StatefulSet, the PVC (`5Gi`, `server-storage`) and the Service `cluster1-dc1-service`. A StatefulSet gives each Cassandra pod a stable identity (`cluster1-dc1-default-sts-0`) and its own PVC, which follows the pod if it’s rescheduled.

**What changes per environment:**

|  | Kind | EKS |
| --- | --- | --- |
| StorageClass | `standard` (Rancher local-path provisioner), already installed | `gp3` via the **EBS CSI driver** add-on |
| Fix to the repo | Use `standard`, or drop `storageClassName` to take the default | New StorageClass `gp3`, `WaitForFirstConsumer`, encrypted |
| Cassandra | Current cass-operator / K8ssandra, or one simple StatefulSet | Same, 3 replicas across 3 AZs, or replace with Amazon Keyspaces |

## Tools: Dashboard, Helm, k9s, operators

**Kubernetes Dashboard** is a web UI for the cluster: workloads, logs, events, YAML. It talks to the same API server as `kubectl`. Recent versions install through Helm:

```bash
helm repo add kubernetes-dashboard https://kubernetes.github.io/dashboard/
helm upgrade --install kubernetes-dashboard kubernetes-dashboard/kubernetes-dashboard \
  --create-namespace --namespace kubernetes-dashboard
kubectl -n kubernetes-dashboard port-forward svc/kubernetes-dashboard-kong-proxy 8443:443
# open https://localhost:8443 and log in with a ServiceAccount token (kubectl create token <account> -n <ns>)
```

Never expose the Dashboard publicly or give its account `cluster-admin` outside a lab. On EKS the AWS console already shows workloads, and **k9s** (a terminal UI) is the faster daily tool: `k9s -n spring-boot-service`.

**Helm** is Kubernetes’ package manager. A **chart** is a folder of templated manifests plus a `values.yaml`; a **release** is one installed copy.

| Concept | Meaning |
| --- | --- |
| Chart | `Chart.yaml` + `templates/*.yaml` with `{{ .Values.x }}` placeholders + `values.yaml` defaults |
| Values | Per-environment settings (`values-kind.yaml`, `values-eks.yaml`): image, replicas, resources |
| Release | `helm install products ./chart -f values-kind.yaml` creates one; `helm upgrade` changes it; `helm rollback products 1` undoes it |
| Repository | Where public charts live (ingress-nginx, AWS Load Balancer Controller, K8ssandra, Dashboard) |

**For this repo:** the three services share almost the same Deployment, Service, ConfigMap and RBAC files. One chart, `charts/microservice`, installed three times with different values, removes that duplication. That’s a planned improvement for the EKS phase; Kind first uses the plain manifests so you see every object. **Kustomize** (built into `kubectl apply -k`) is the template-free alternative: a base plus per-environment patches.

**Operators** extend the API with **custom resources (CRDs)** and a controller that manages them. The repo’s `CassandraDatacenter` is one: you declare “a 1-node Cassandra datacenter”, and the operator creates the StatefulSet, Services and PVCs, and handles scaling and repairs. Other common ones: cert-manager, Karpenter (node scaling on EKS), External Secrets.

**Other tools worth knowing:** `kubectl logs -f`, `kubectl exec -it`, `kubectl port-forward` (debugging); `kubectx` and `kubens` (switch cluster and namespace); `metrics-server` (needed for `kubectl top` and the HPA); Lens or Headlamp (desktop UIs).

## Kind on the laptop vs EKS on AWS

The Kubernetes objects stay the same; what changes is who provides the cluster, the load balancer, the disks and the identity.

| Concern | Kind (Phase 0 Level 3) | EKS (Phase 5, Option C) |
| --- | --- | --- |
| Control plane | A Docker container on your laptop | Managed by AWS across 3 AZs (hourly charge per cluster) |
| Worker nodes | Docker containers | EC2 managed node groups, Karpenter, or Fargate |
| Images | `kind load docker-image`, `imagePullPolicy: Never` or `IfNotPresent` | Amazon ECR, `IfNotPresent` |
| Pod networking | kindnet | Amazon VPC CNI (pods get real VPC IPs) |
| Service `LoadBalancer` | Stays `<pending>` (or use MetalLB / cloud-provider-kind) | AWS creates an NLB |
| Ingress controller | ingress-nginx, with `extraPortMappings` in the kind config | AWS Load Balancer Controller → ALB |
| Storage | `standard` (local-path) | EBS CSI driver, `gp3` StorageClass |
| Secrets | Kubernetes Secret | Secret + KMS encryption, or Secrets Manager via External Secrets |
| Pod access to AWS APIs | n/a | EKS Pod Identity (IAM role per ServiceAccount) |
| Human access | Your kubeconfig, cluster-admin | IAM → EKS access entries → Kubernetes RBAC |
| Autoscaling | HPA (with metrics-server) | HPA for pods + Karpenter for nodes |
| Observability | `kubectl logs`, Dashboard, k9s | CloudWatch Container Insights, X-Ray / OpenTelemetry |
| Cost | Free | Control plane + nodes + load balancers + NAT |

**Changes the repo needs for both:** Ingress `apiVersion` to `networking.k8s.io/v1` and pointing at the gateway; Dockerfiles on `eclipse-temurin:11-jre`; a StorageClass that exists on that cluster; resource requests; a current Cassandra operator (or Keyspaces on EKS).

## Hands-on labs on Kind, interview questions, sources

Short labs to learn each concept on your laptop before Level 3 deploys the full app. Each takes 10–20 minutes; delete the cluster when done (`kind delete cluster --name lab`).

- [ ] **API and objects:** `kind create cluster --name lab`, then `kubectl get nodes`, `kubectl api-resources`, `kubectl explain pod.spec.containers.readinessProbe`. Look at the control plane pods: `kubectl -n kube-system get pods`.
- [ ] **Deployment, self-healing, rollout:** `kubectl create deployment web --image=nginx --replicas=2`; delete one pod and watch it come back (`kubectl get pods -w`); `kubectl set image deploy/web nginx=nginx:1.27`, then `kubectl rollout undo deploy/web`.
- [ ] **Service and DNS:** `kubectl expose deploy web --port 80`; from a throwaway pod, `kubectl run t --rm -it --image=busybox -- wget -qO- web.default.svc.cluster.local`.
- [ ] **ConfigMap and Secret:** create one of each, inject them as env vars into a pod, `kubectl exec` and print them. Change the ConfigMap and see that env vars don’t update but mounted files do.
- [ ] **RBAC:** create a ServiceAccount with a Role that can only `get configmaps`; test with `kubectl auth can-i get secrets --as=system:serviceaccount:default:<name>` (expect `no`).
- [ ] **Volumes:** create a PVC on the `standard` StorageClass, mount it in a pod, write a file, delete the pod, recreate it, and check the file is still there.
- [ ] **Ingress:** create the cluster with `extraPortMappings` for 80/443, install ingress-nginx for Kind, and route `/` to `web`.
- [ ] **NetworkPolicy:** deny all ingress in a namespace, confirm the `wget` above fails, then allow one label. Check first that your Kind version’s CNI enforces policies; if not, use Calico.
- [ ] **Helm and Dashboard:** install the Dashboard with Helm, log in with a token, and find the pods from the earlier labs; `helm list -A`, `helm uninstall`.

**Interview questions you should be able to answer from this repo**

1. Liveness vs readiness: what happens to product-service when each fails?
2. How does the gateway find product-service? (Service + CoreDNS name, port 80 → targetPort 8083.)
3. Why does product-service need a Role and RoleBinding? (Spring Cloud Kubernetes reads ConfigMaps through the API.) What’s wrong with the current one?
4. Ingress vs a `LoadBalancer` Service vs the Spring Cloud Gateway: which does what, and why route Ingress to the gateway?
5. Why run Cassandra as a StatefulSet with PVCs, not a Deployment? Why `WaitForFirstConsumer` on EKS?
6. ConfigMap as env var, mounted file, or API read: trade-offs for reload and security.
7. Kubernetes RBAC vs IAM on EKS: who controls what?
8. Helm vs Kustomize: when would you pick each?

**Sources**

- [Kubernetes documentation: concepts](https://kubernetes.io/docs/concepts/)
- [kind quick start](https://kind.sigs.k8s.io/docs/user/quick-start/) and [kind ingress guide](https://kind.sigs.k8s.io/docs/user/ingress/)
- [Helm documentation](https://helm.sh/docs/)
- [Kubernetes Dashboard](https://github.com/kubernetes/dashboard)
- [Amazon EKS best practices guide](https://docs.aws.amazon.com/eks/latest/best-practices/introduction.html)
- [Spring Cloud Kubernetes reference](https://docs.spring.io/spring-cloud-kubernetes/reference/)
