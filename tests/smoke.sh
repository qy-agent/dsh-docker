#!/usr/bin/env bash
set -Eeuo pipefail

container_engine="${CONTAINER_ENGINE:-docker}"
test_image="${DSH_TEST_IMAGE:-dsh-docker:local}"
initial_image="${DSH_TEST_UPGRADE_FROM:-$test_image}"
repository_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
test_identifier="dsh-docker-smoke-$(date +%s)-$$"
test_volume="$test_identifier-home"
test_container="$test_identifier-web"
temporary_directory="$(mktemp -d /tmp/dsh-docker-smoke.XXXXXX)"
security_options=(--security-opt seccomp=unconfined --security-opt apparmor=unconfined)
if [[ "${container_engine##*/}" == podman ]]; then
    security_options+=(--security-opt unmask=ALL)
else
    security_options+=(--security-opt systempaths=unconfined)
fi

print_logs() {
    if "$container_engine" inspect "$test_container" >/dev/null 2>&1; then
        "$container_engine" logs "$test_container" 2>&1 \
            | sed -E 's@([?&#](token|auth|key)=)[^[:space:]&#]+@\1<redacted>@g' >&2 || true
    fi
}
cleanup() {
    local result=$?
    if [[ $result != 0 ]]; then print_logs; fi
    "$container_engine" rm -f "$test_container" >/dev/null 2>&1 || true
    "$container_engine" volume rm "$test_volume" >/dev/null 2>&1 || true
    rm -rf -- "$temporary_directory"
    return "$result"
}
trap cleanup EXIT

start_web() {
    local image="$1"
    "$container_engine" run -d --name "$test_container" \
        --shm-size 1g \
        "${security_options[@]}" \
        --volume "$test_volume:/home/node" --publish 127.0.0.1::3080 \
        --env DSH_PUBLIC_URL=http://localhost:3080/ \
        --env DSH_TRUSTED_HOSTS=127.0.0.1 \
        --env HTTP_PROXY= --env HTTPS_PROXY= --env ALL_PROXY= \
        --env http_proxy= --env https_proxy= --env all_proxy= \
        "$image" >/dev/null
    for attempt in {1..60}; do
        if [[ "$("$container_engine" inspect --format '{{.State.Running}}' "$test_container")" != true ]]; then
            printf 'The Web container exited during startup.\n' >&2
            return 1
        fi
        if "$container_engine" exec --user node "$test_container" \
            node /usr/local/lib/dsh-docker/healthcheck.mjs >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    printf 'The Web UI did not become ready within 60 seconds.\n' >&2
    return 1
}

check_runtime() {
    "$container_engine" exec --user node "$test_container" bash -euc '
        test "$(id -u)" = 1000
        test "$HOME" = /home/node
        dsh --version
        mnemon --version
        gh --version
        chromium --version
        agent-browser --version
        agent-browser skills get core > /dev/null
        bwrap --version
        python -c "import docx, openpyxl, pptx, pypdf"
        node -e '\''const fs=require("node:fs"); const p=JSON.parse(fs.readFileSync(process.env.DSH_HOME+"/profiles/web/package.json")); for(const name of ["dsh-mnemon","@tencent-connect/dsh-qqbot"]) { if(!p.dsh.profile.bundles.includes(name)) throw new Error(name+" is disabled"); if(!fs.existsSync(process.env.DSH_HOME+"/profiles/web/node_modules/"+name)) throw new Error(name+" is missing"); }'\''
    '
    printf 'Checking the native terminal as the node user...\n'
    "$container_engine" exec --interactive --user node "$test_container" \
        node --input-type=module < "$repository_directory/tests/terminal_smoke.mjs"
    printf 'Checking DSH bubblewrap confinement as the node user...\n'
    "$container_engine" exec --interactive --user node "$test_container" \
        node --input-type=module < "$repository_directory/tests/sandbox_smoke.mjs"
    printf 'Checking headless browser automation as the node user...\n'
    "$container_engine" exec --interactive --user node "$test_container" \
        python - < "$repository_directory/tests/browser_smoke.py"
}

check_web() {
    local host_port
    host_port="$("$container_engine" port "$test_container" 3080/tcp | head -n 1)"
    python3 "$repository_directory/tests/authenticated_web.py" \
        "$container_engine" "$test_container" "http://$host_port/" "$temporary_directory"
}

snapshot_profile() {
    "$container_engine" exec --user node "$test_container" bash -euc '
        cd "$DSH_HOME/profiles/web"
        sha256sum package.json pnpm-lock.yaml cordis.patch.yml \
            node_modules/dsh-mnemon/package.json \
            node_modules/@tencent-connect/dsh-qqbot/package.json \
            node_modules/dsh-docker-smoke-plugin/index.mjs
    '
}

if [[ -n "${DSH_TEST_UPGRADE_FROM:-}" ]]; then
    for image in "$initial_image" "$test_image"; do
        if ! "$container_engine" image inspect "$image" >/dev/null 2>&1; then
            "$container_engine" pull "$image"
        fi
    done
    initial_id="$("$container_engine" image inspect --format '{{.Id}}' "$initial_image")"
    target_id="$("$container_engine" image inspect --format '{{.Id}}' "$test_image")"
    if [[ "$initial_id" == "$target_id" ]]; then
        printf 'Upgrade tests require different source and target images.\n' >&2
        exit 1
    fi
    printf 'Checking upgrade from %s to %s...\n' "$initial_image" "$test_image"
fi

"$container_engine" volume create "$test_volume" >/dev/null
printf 'Checking a fresh home and Web startup...\n'
start_web "$initial_image"
if [[ -z "${DSH_TEST_UPGRADE_FROM:-}" ]]; then
    check_runtime
fi
check_web

printf 'Installing an additional bundle into the running container...\n'
python3 - "$repository_directory/tests/fixtures/plugin" "$temporary_directory/plugin.tgz" <<'PY'
from pathlib import Path
import sys, tarfile
source = Path(sys.argv[1])
with tarfile.open(sys.argv[2], 'w:gz') as archive:
    for path in sorted(source.iterdir()):
        archive.add(path, arcname='package/' + path.name)
PY
"$container_engine" cp "$temporary_directory/plugin.tgz" "$test_container:/home/node/.dsh/smoke-plugin.tgz"
"$container_engine" exec --user node "$test_container" \
    dsh plugin --profile web add -w file:/home/node/.dsh/smoke-plugin.tgz
"$container_engine" exec --user node "$test_container" bash -euc '
    printf "\n# DSH_DOCKER_USER_CONFIGURATION\n- id: docker-smoke-plugin\n  config:\n    marker: DSH_DOCKER_PERSISTENT_CONFIGURATION\n" >> "$DSH_HOME/profiles/web/cordis.patch.yml"
    mkdir -p "$HOME/.dsh-qqbot"
    printf "persistent QQ Bot state\n" > "$HOME/.dsh-qqbot/docker-smoke-state"
    printf "persistent workspace\n" > "$HOME/workspaces/default/docker-smoke-file"
    mnemon --store docker-smoke remember "DSH_DOCKER_PERSISTENT_MEMORY" --no-diff
'
snapshot_profile > "$temporary_directory/profile-before.sha256"

printf 'Recreating the container with the same home using %s...\n' "$test_image"
"$container_engine" stop --time 45 "$test_container" >/dev/null
"$container_engine" rm "$test_container" >/dev/null
start_web "$test_image"
snapshot_profile > "$temporary_directory/profile-after.sha256"
if ! cmp -s "$temporary_directory/profile-before.sha256" "$temporary_directory/profile-after.sha256"; then
    printf 'The target image changed the persisted plugin versions or configuration.\n' >&2
    diff -u "$temporary_directory/profile-before.sha256" "$temporary_directory/profile-after.sha256" >&2 || true
    exit 1
fi
"$container_engine" exec --user node "$test_container" bash -euc '
    test -f "$DSH_HOME/profiles/web/node_modules/dsh-docker-smoke-plugin/index.mjs"
    node -e '\''const fs=require("node:fs"); const p=JSON.parse(fs.readFileSync(process.env.DSH_HOME+"/profiles/web/package.json")); if(!p.dsh.profile.bundles.includes("dsh-docker-smoke-plugin")) throw new Error("Installed bundle was lost");'\''
    rg --quiet DSH_DOCKER_USER_CONFIGURATION "$DSH_HOME/profiles/web/cordis.patch.yml"
    rg --quiet "persistent QQ Bot state" "$HOME/.dsh-qqbot/docker-smoke-state"
    rg --quiet "persistent workspace" "$HOME/workspaces/default/docker-smoke-file"
    mnemon --store docker-smoke recall DSH_DOCKER_PERSISTENT_MEMORY --basic \
        | rg --quiet DSH_DOCKER_PERSISTENT_MEMORY
'
"$container_engine" logs "$test_container" > "$temporary_directory/recreated.log" 2>&1
grep -Fq DSH_DOCKER_SMOKE_PLUGIN_LOADED "$temporary_directory/recreated.log"
grep -Fq 'DSH_DOCKER_SMOKE_PLUGIN_CONFIG DSH_DOCKER_PERSISTENT_CONFIGURATION' "$temporary_directory/recreated.log"
check_web
if [[ -n "${DSH_TEST_UPGRADE_FROM:-}" ]]; then
    check_runtime
    printf 'Upgrade test passed: the target image loads the preserved plugins and configuration; Web, memory, QQ Bot state, and workspace remain usable.\n'
else
    "$container_engine" exec --user node "$test_container" \
        test -s /home/node/workspaces/default/docker-browser-smoke.png
    printf 'Smoke test passed: DSH bubblewrap and browser automation work; Web, plugins, configuration, memory, QQ Bot state, and workspace survive container recreation.\n'
fi
