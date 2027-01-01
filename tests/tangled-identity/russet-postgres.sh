#!/usr/bin/env bash
# Inside the disposable, loopback-only guest, from the reviewed Russet checkout.
set -euo pipefail
test "$(ls /sys/class/net)" = lo
export PBT_ADMIN_URL=postgresql://postgres@127.0.0.1:55432/postgres
export DATABASE_URL=postgresql://demo:demo@127.0.0.1:55432/payments
export SKIP_WORKFLOW_CLEANUP=1 TEMPORAL_ADDRESS=127.0.0.1:7233

# Reuse the reviewed matrix commands, including the non-owner checkout guard.
matrix=$(mktemp -d)
trap 'rm -rf "$matrix"' EXIT
MATRIX="$matrix" bun -e '
  const job = Bun.YAML.parse(await Bun.file(".github/workflows/ci.yml").text()).jobs.integration;
  const guard = job.steps.find(s => s.if === "matrix.shard.checkout_hold_guard");
  for (const shard of job.strategy.matrix.shard) {
    if (!/^[a-z-]+$/.test(shard.name) || !shard.command) throw Error("Invalid shard");
    const before = shard.checkout_hold_guard ? `(export DATABASE_URL=${guard.env.DATABASE_URL}\n${guard.run}\n)\n` : "";
    // Limit file-level contention without changing concurrency within tests.
    let command = shard.command.replace("--test-concurrency=3", "--test-concurrency=1");
    if (shard.name === "wallet-and-orders") {
      const isolation = "tests/isolation.test.ts";
      if (!command.includes(isolation)) throw Error("Missing isolation suite");
      await Bun.write(`${process.env.MATRIX}/isolation.sh`, `bun run tsx --test ${isolation}`);
      command = command.replace(isolation, "");
    }
    await Bun.write(`${process.env.MATRIX}/${shard.name}.sh`, before + command);
  }
'

for shard in "$matrix"/*.sh; do (
  echo "Starting ${shard##*/}"
  dir=$(mktemp -d)
  export PGDATA="$dir/data"
  pids=()
  check_services() {
    for pid in "${pids[@]}"; do kill -0 "$pid"; done
  }
  cleanup() {
    if (( ${#pids[@]} )); then
      kill "${pids[@]}" 2>/dev/null || true
      wait || true
    fi
    pg_ctl -m immediate stop >/dev/null || true
    rm -rf "$dir"
  }
  initdb -U postgres --locale=C --encoding=UTF8 --auth=trust --no-sync >/dev/null
  pg_ctl -l "$dir/postgres.log" -o "-k $dir -h 127.0.0.1 -p 55432 -F -c synchronous_commit=off -c full_page_writes=off -c max_connections=300" start
  trap cleanup EXIT
  psql "$PBT_ADMIN_URL" -X -v ON_ERROR_STOP=1 -c 'CREATE ROLE demo LOGIN CREATEDB' -c 'CREATE DATABASE payments OWNER demo'
  bun run migrate
  # Isolation starts its own API and inspects the outbox without a dispatcher.
  if [[ ${shard##*/} == isolation.sh ]]; then
    bash -eo pipefail "$shard"
    echo "Passed isolation.sh"
    exit 0
  fi
  temporal server start-dev --ip 127.0.0.1 --headless --log-level error \
    --dynamic-config-value matching.useNewMatcher=true --dynamic-config-value matching.enableFairness=true >"$dir/temporal.log" 2>&1 &
  pids+=("$!")
  for i in {1..90}; do
    check_services
    if temporal operator cluster health 2>/dev/null | grep -q SERVING; then break; fi
    sleep 1
  done
  temporal operator cluster health | grep -q SERVING
  for service in api worker dispatch; do
    node --import tsx "src/$service.ts" >"$dir/$service.log" 2>&1 &
    pids+=("$!")
  done
  for i in {1..120}; do
    check_services
    if grep -q RUNNING "$dir/worker.log" && curl -fsS http://127.0.0.1:3000/api/health >/dev/null; then break; fi
    sleep 1
  done
  grep -q RUNNING "$dir/worker.log"
  curl -fsS http://127.0.0.1:3000/api/health >/dev/null
  bash -eo pipefail "$shard"
  check_services
  echo "Passed ${shard##*/}"
); done
