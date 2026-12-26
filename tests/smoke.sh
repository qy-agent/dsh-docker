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
test_offline_volume=''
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
    if [[ -n "$test_offline_volume" ]]; then
        "$container_engine" volume rm "$test_offline_volume" >/dev/null 2>&1 || true
    fi
    rm -rf -- "$temporary_directory"
    return "$result"
}
trap cleanup EXIT

start_web() {
    local image="$1"
    local desktop_options=()
    if [[ "${2:-}" == desktop ]]; then
        desktop_options=(--env DSH_DESKTOP_ENABLED=1 --env DSH_NOVNC_ENABLED=1
            --env DSH_NOVNC_PASSWORD=OnlyTest --env DSH_DESKTOP_RESOLUTION=1280x800)
    fi
    "$container_engine" run -d --name "$test_container" \
        --hostname dsh --shm-size 1g "${desktop_options[@]}" \
        "${security_options[@]}" \
        --volume "$test_volume:/home/node" --publish 127.0.0.1::3080 \
        --env DSH_PUBLIC_URL=http://localhost:3080/ \
        --env DSH_TRUSTED_HOSTS=127.0.0.1 \
        --env "HTTP_PROXY=${DSH_TEST_HTTP_PROXY:-}" --env "HTTPS_PROXY=${DSH_TEST_HTTPS_PROXY:-}" --env ALL_PROXY= \
        --env "http_proxy=${DSH_TEST_HTTP_PROXY:-}" --env "https_proxy=${DSH_TEST_HTTPS_PROXY:-}" --env all_proxy= \
        "$image" >/dev/null
    for attempt in {1..360}; do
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
    printf 'The Web UI did not become ready within 360 seconds, including plugin updates.\n' >&2
    return 1
}

check_desktop() {
    printf 'Checking the desktop, noVNC login and persistent Chromium...\n'
    "$container_engine" exec --user node --env DISPLAY=:99 "$test_container" bash -euc '
        wmctrl -m | rg -q "Name: Openbox"
        test "$(bwrap --ro-bind / / --dev /dev --unshare-pid --proc /proc --die-with-parent \
            --tmpfs /tmp -- xdotool getdisplaygeometry)" = "1280 800"
        agent-browser --session viewer open "http://127.0.0.1:6080/vnc.html?autoconnect=true"
        agent-browser --session viewer wait "#noVNC_password_input"
        agent-browser --session viewer fill "#noVNC_password_input" OnlyTest
        agent-browser --session viewer click "#noVNC_credentials_button"
        agent-browser --session viewer wait --fn "document.documentElement.classList.contains(\"noVNC_connected\")"
        agent-browser --session viewer wait --fn "document.querySelector(\"canvas\")?.getContext(\"2d\")
            .getImageData(0, 0, 8, 8).data.some((value, index) => index % 4 !== 3 && value > 0)"
        agent-browser --session viewer close
        open_main() {
            xdotool mousemove 100 100 click 3 key Down Return
            timeout 15 xdotool search --sync --onlyvisible --class "^chromium$" >/dev/null
        }
        profile="$HOME/.config/agent-browser/main"
        open_main
        agent-browser --session main open chrome://sandbox/
        agent-browser --session main get text body | grep -Fq "You are adequately sandboxed."
        xdotool key ctrl+1
        timeout 5 xdotool getactivewindow windowminimize --sync
        open_main
        agent-browser --session main tab list --json | jq -e ".data.tabs | length == 1" >/dev/null
        xdotool getactivewindow getwindowname | grep -Fq "Sandbox Status"
        test -L "$profile/SingletonLock"
        scrot "$HOME/Pictures/desktop.png"
        test -s "$HOME/Pictures/desktop.png"
    '
    "$container_engine" stop --time 45 "$test_container" >/dev/null
    "$container_engine" run --rm --network none --volume "$test_volume:/home/node" "$test_image" bash -euc '
        profile="$HOME/.config/agent-browser/main"
        test -s "$profile/Default/Preferences"
        test ! -L "$profile/SingletonLock"
    '
}

check_runtime() {
    "$container_engine" exec --user node "$test_container" bash -euc '
        test "$(id -u)" = 1000
        test "$HOME" = /home/node
        test -w "$DSH_AGENTS_HOME/AGENTS.md"
        rg --quiet "agent-browser skills get core" "$DSH_AGENTS_HOME/AGENTS.md"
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
        node -e '\''const fs=require("node:fs"); const p=JSON.parse(fs.readFileSync("package.json")); const seed=JSON.parse(fs.readFileSync("/opt/dsh-seed/profiles/web/package.json")); for(const name of Object.keys(seed.dependencies)) { delete p.dependencies?.[name]; delete p.optionalDependencies?.[name]; delete p.devDependencies?.[name]; } console.log(JSON.stringify(p));'\''
        sha256sum cordis.patch.yml node_modules/dsh-docker-smoke-plugin/package.json \
            node_modules/dsh-docker-smoke-plugin/index.mjs
    '
}

check_image_plugins() {
    "$container_engine" exec --user node "$test_container" node -e '
        const fs = require("node:fs");
        const { createRequire } = require("node:module");
        const profile = process.env.DSH_HOME + "/profiles/web";
        const manifest = JSON.parse(fs.readFileSync(profile + "/package.json"));
        const seed = JSON.parse(fs.readFileSync("/opt/dsh-seed/profiles/web/package.json"));
        const yaml = createRequire("/opt/dsh/package.json")("js-yaml");
        const lock = yaml.load(fs.readFileSync(profile + "/pnpm-lock.yaml", "utf8"));
        for (const [name, version] of Object.entries(seed.dependencies)) {
            if (!(name in manifest.dependencies)) continue;
            if (manifest.dependencies[name] !== version) throw new Error(name + " did not follow the image version");
            const installed = JSON.parse(fs.readFileSync(profile + "/node_modules/" + name + "/package.json"));
            if (installed.version !== version) throw new Error(name + " installed the wrong version");
            if (lock.importers["."].dependencies[name].specifier !== version) throw new Error(name + " has a stale lockfile");
        }
        if (!fs.existsSync(profile + "/.dsh-docker-plugins.json")) throw new Error("Plugin synchronization was not recorded");
        console.log("Built-in plugin manifests, installed versions and lockfile match the image.");
    '
}

check_offline_upgrade() {
    test_offline_volume="$test_identifier-offline-home"
    "$container_engine" volume create "$test_offline_volume" >/dev/null
    printf 'Checking a built-in-only upgrade without network access...\n'
    "$container_engine" run --rm --network none --volume "$test_offline_volume:/home/node" \
        "$initial_image" true
    "$container_engine" run --rm --network none --volume "$test_offline_volume:/home/node" \
        "$initial_image" sha256sum /home/node/.dsh/profiles/web/cordis.patch.yml \
        > "$temporary_directory/offline-before.sha256"
    "$container_engine" run --rm --network none --volume "$test_offline_volume:/home/node" \
        "$test_image" true
    "$container_engine" run --rm --network none --volume "$test_offline_volume:/home/node" \
        "$test_image" sha256sum /home/node/.dsh/profiles/web/cordis.patch.yml \
        > "$temporary_directory/offline-after.sha256"
    cmp "$temporary_directory/offline-before.sha256" "$temporary_directory/offline-after.sha256"
    "$container_engine" run --rm --network none --volume "$test_offline_volume:/home/node" "$test_image" node -e '
        const fs = require("node:fs");
        const profile = process.env.DSH_HOME + "/profiles/web";
        const manifest = JSON.parse(fs.readFileSync(profile + "/package.json"));
        const seed = JSON.parse(fs.readFileSync("/opt/dsh-seed/profiles/web/package.json"));
        for (const [name, version] of Object.entries(seed.dependencies)) {
            const installed = JSON.parse(fs.readFileSync(profile + "/node_modules/" + name + "/package.json"));
            if (manifest.dependencies[name] !== version || installed.version !== version) throw new Error(name + " was not updated offline");
        }
        console.log("Offline upgrade preserved configuration and installed the image plugin versions.");
    '
    "$container_engine" volume rm "$test_offline_volume" >/dev/null
    test_offline_volume=''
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
    check_offline_upgrade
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
printf 'Preparing an older built-in declaration and a user plugin in devDependencies...\n'
"$container_engine" exec --user node "$test_container" node -e '
    const fs = require("node:fs");
    const profile = process.env.DSH_HOME + "/profiles/web";
    const manifest = JSON.parse(fs.readFileSync(profile + "/package.json"));
    manifest.dependencies["dsh-mnemon"] = "0.0.0-docker-smoke";
    manifest.devDependencies = { ...manifest.devDependencies,
        "dsh-docker-smoke-plugin": manifest.dependencies["dsh-docker-smoke-plugin"] };
    delete manifest.dependencies["dsh-docker-smoke-plugin"];
    fs.writeFileSync(profile + "/package.json", JSON.stringify(manifest, null, 2) + "\n");
    fs.rmSync(profile + "/.dsh-docker-plugins.json", { force: true });
'
snapshot_profile > "$temporary_directory/profile-before.sha256"

printf 'Recreating the container with the same home using %s...\n' "$test_image"
"$container_engine" stop --time 45 "$test_container" >/dev/null
"$container_engine" rm "$test_container" >/dev/null
start_web "$test_image" desktop
snapshot_profile > "$temporary_directory/profile-after.sha256"
if ! cmp -s "$temporary_directory/profile-before.sha256" "$temporary_directory/profile-after.sha256"; then
    printf 'The target image changed user plugin versions, enablement or configuration.\n' >&2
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
grep -Fq 'image-managed plugins updated' "$temporary_directory/recreated.log"
check_image_plugins
check_web
if [[ -n "${DSH_TEST_UPGRADE_FROM:-}" ]]; then
    check_runtime
    check_desktop
    printf 'Upgrade test passed: built-in plugins follow the image, user plugins and configuration are preserved; Web, memory, QQ Bot state, and workspace remain usable.\n'
else
    "$container_engine" exec --user node "$test_container" \
        test -s /home/node/workspaces/default/docker-browser-smoke.png
    check_desktop
    printf 'Smoke test passed: built-in plugin synchronization, DSH bubblewrap and browser automation work; user plugins, configuration, memory, QQ Bot state, and workspace survive container recreation.\n'
fi
