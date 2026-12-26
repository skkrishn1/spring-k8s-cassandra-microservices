# local-env.sh: Phase 0 local environment for spring-k8s-cassandra-microservices
#
# SOURCE this file (don't execute it), from the repo root:
#     source scripts/local-env.sh
# Executing it (./local-env.sh) runs in a child shell, so the exports
# and commands would vanish when the script ends.
#
# Works in both bash and zsh.

# --- Java 11 (the project targets 11; Groovy 2.5 in the deps breaks on 17) ---
export J11="${J11:-/usr/lib/jvm/java-11-openjdk-amd64/bin/java}"   # override by setting J11 before sourcing

# --- Turn off Spring Cloud Kubernetes outside a cluster ---
export SPRING_CLOUD_KUBERNETES_ENABLED=false
export SPRING_CLOUD_KUBERNETES_CONFIG_ENABLED=false
export SPRING_CLOUD_KUBERNETES_SECRETS_ENABLED=false
export SPRING_CLOUD_KUBERNETES_DISCOVERY_ENABLED=false
export SPRING_MAIN_CLOUDPLATFORM=NONE

# --- Command lines for each service (arrays work in bash and zsh) ---
PRODUCT_CMD=( "$J11" -jar microservice-spring-boot/target/microservice-spring-boot-1.0-SNAPSHOT.jar )

ORDER_CMD=( "$J11" -jar microservice-spring-data/target/microservice-spring-data-1.0-SNAPSHOT.jar
  --spring.data.cassandra.contact-points=localhost
  --spring.data.cassandra.port=9042
  --spring.data.cassandra.local-datacenter=dc1
  --spring.data.cassandra.schema-action=create-if-not-exists )

GATEWAY_CMD=( "$J11" -jar gateway-service/target/gateway-service-1.0-SNAPSHOT.jar
  '--spring.cloud.gateway.routes[0].id=products'
  '--spring.cloud.gateway.routes[0].uri=http://localhost:8083'
  '--spring.cloud.gateway.routes[0].predicates[0]=Path=/api/products/**'
  '--spring.cloud.gateway.routes[1].id=orders'
  '--spring.cloud.gateway.routes[1].uri=http://localhost:8081'
  '--spring.cloud.gateway.routes[1].predicates[0]=Path=/api/orders/**' )

# =====================================================================
# Cassandra
# =====================================================================
cass-start() {
  if docker ps -a --format '{{.Names}}' | grep -qx cassandra; then
    docker start cassandra >/dev/null
  else
    docker run -d --name cassandra -p 9042:9042 \
      -e CASSANDRA_DC=dc1 -e CASSANDRA_ENDPOINT_SNITCH=GossipingPropertyFileSnitch \
      -e MAX_HEAP_SIZE=1G -e HEAP_NEWSIZE=200M \
      cassandra:3.11 >/dev/null
  fi
  echo "Waiting for Cassandra to report UN (up/normal)..."
  until docker exec cassandra nodetool status 2>/dev/null | grep -q '^UN'; do sleep 5; done
  echo "Cassandra is up."
}

# =====================================================================
# Option 1: one terminal per service (live logs on screen)
# =====================================================================
run-product() { "${PRODUCT_CMD[@]}"; }
run-order()   { "${ORDER_CMD[@]}"; }
run-gateway() { "${GATEWAY_CMD[@]}"; }

# =====================================================================
# Option 2: everything from one terminal (background + log files)
# =====================================================================

# _bg <name> <command...>: start in background, log to logs/<name>.log, save PID
_bg() {
  local name=$1; shift
  if [ -f "logs/$name.pid" ] && kill -0 "$(cat "logs/$name.pid")" 2>/dev/null; then
    echo "$name already running (PID $(cat "logs/$name.pid"))"
    return 0
  fi
  nohup "$@" > "logs/$name.log" 2>&1 &
  echo $! > "logs/$name.pid"
  disown 2>/dev/null
  echo "Started $name (PID $(cat "logs/$name.pid")), log: logs/$name.log"
}

# _wait_health <name> <actuator port>: poll /actuator/health for up to 2 minutes
_wait_health() {
  local name=$1 port=$2 i=0
  printf 'Waiting for %s on :%s ' "$name" "$port"
  while [ $i -lt 60 ]; do
    if curl -s "localhost:$port/actuator/health" | grep -q '"UP"'; then
      echo " UP"
      return 0
    fi
    if ! kill -0 "$(cat "logs/$name.pid")" 2>/dev/null; then
      echo " CRASHED. Last lines of logs/$name.log:"
      tail -n 20 "logs/$name.log"
      return 1
    fi
    printf '.'
    sleep 2
    i=$((i + 1))
  done
  echo " TIMED OUT. Check: tail -n 50 logs/$name.log"
  return 1
}

run-all() {
  mkdir -p logs
  cass-start || return 1
  _bg product "${PRODUCT_CMD[@]}"
  _bg order   "${ORDER_CMD[@]}"
  _wait_health product 8084 || return 1
  _wait_health order   8082 || return 1
  _bg gateway "${GATEWAY_CMD[@]}"
  _wait_health gateway 8085 || return 1
  echo
  echo "All services up:"
  echo "  gateway  http://localhost:8080   (actuator :8085)"
  echo "  product  http://localhost:8083   (actuator :8084, Swagger /swagger-ui.html)"
  echo "  order    http://localhost:8081   (actuator :8082)"
  echo "Follow a log:  tail -f logs/order.log      Test:  smoke-test"
}

# stop-all            stops the three services, leaves Cassandra running
# stop-all --cass     also stops the Cassandra container (data is kept)
stop-all() {
  local name pid
  for name in gateway order product; do
    if [ -f "logs/$name.pid" ]; then
      pid=$(cat "logs/$name.pid")
      if kill "$pid" 2>/dev/null; then
        echo "Stopped $name (PID $pid)"
      else
        echo "$name was not running"
      fi
      rm -f "logs/$name.pid"
    fi
  done
  if [ "$1" = "--cass" ]; then
    docker stop cassandra >/dev/null && echo "Stopped Cassandra"
  fi
}

# svc-status: health of each service and Cassandra
svc-status() {
  local name port
  for pair in product:8084 order:8082 gateway:8085; do
    name=${pair%%:*}; port=${pair##*:}
    printf '%-8s ' "$name"
    curl -s --max-time 2 "localhost:$port/actuator/health" || printf 'DOWN'
    echo
  done
  printf '%-8s ' cassandra
  docker exec cassandra nodetool status 2>/dev/null | grep -q '^UN' && echo UN || echo DOWN
}

# =====================================================================
# Quick test through the gateway
# =====================================================================
smoke-test() {
  for p in 8084 8082 8085; do
    printf 'actuator %s: ' "$p"; curl -s "localhost:$p/actuator/health"; echo
  done
  curl -i -X POST localhost:8080/api/products/add -H 'Content-Type: application/json' \
    -d '{"name":"mobile","id":"123e4567-e89b-12d3-a456-556642440000","description":"iPhone","price":"500.00"}'
  echo
  curl -i localhost:8080/api/products/search/mobile
  echo
}

echo "Local env loaded (Java 11, Kubernetes config off)."
echo "One terminal:  run-all | svc-status | smoke-test | stop-all [--cass]"
echo "Per terminal:  cass-start | run-product | run-order | run-gateway"
