#!/bin/bash

# Runs only the unit tests a change can affect, in parallel on simulators of its own, or all of them.
#
# Usage: scripts/test-affected.sh [--base <rev>] [--all] [--list] [--no-host]
#
#   --base <rev>  compare the working tree with <rev> (default: the merge base with origin/main,
#                 else HEAD~1); committed, staged, unstaged and untracked files all count
#   --all         every test bundle of the scheme `Nyx` (UI tests excluded) and the host tests
#   --list        print the bundles and stop
#   --no-host     skip scripts/test-host.sh
#
# The changed files map to SwiftPM targets by their folder (`Sources/<target>`, `Tests/<target>`,
# or the `path:` of the manifest), and the targets that depend on them, taken from `swift package
# dump-package` of NyxCore, NyxLogic, NyxKit and NaviaBindings, give the test bundles. A changed
# `Package.swift` counts for every target of its package, and a changed project, scheme, config or
# Navia build runs everything. The host tests (scripts/test-host.sh) run when NyxCore or NyxLogic
# is among the changed or depended-on packages of the change, that is, when one of their targets
# changed. App/, the extensions and the UI tests map to no unit test bundle.
#
# How the bundles run in parallel: the script makes NYX_WORKERS simulators of its own (and deletes
# them at the end), and each worker takes the next bundle, the one with the most tests first, and
# runs it with `xcodebuild test-without-building -parallel-testing-enabled NO`. So every bundle is
# one process on one simulator, serial inside, and no two bundles ever share a simulator, a
# Keychain, an app group container or a defaults domain. Xcode's own parallel testing is not used
# for this: it runs the tests of one process in parallel, and the unit tests are not written for
# that (a parallel run of NyxDataTests aborts with SIGABRT), where one process per bundle is how
# every bundle has always run.
#
# Environment:
#   NYX_SIM_IDS       space-separated ids of simulators to use as the workers, which the script
#                     boots when needed and leaves in place; without it the script makes its own
#   NYX_SIM_DEVICE    device type of the workers' own simulators (default: iPhone 17)
#   NYX_WORKERS       simulators and bundles at the same time (default: 4)
#   NYX_DERIVED_DATA  derived data folder (default: Xcode's own)
#   NYX_RESULT_DIR    where the logs and .xcresult files go (default: a new temporary folder)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

base=""
run_all=0
list_only=0
run_host=1
while [ $# -gt 0 ]; do
    case "$1" in
        --base) base="${2:?--base needs a revision}"; shift 2 ;;
        --all) run_all=1; shift ;;
        --list) list_only=1; shift ;;
        --no-host) run_host=0; shift ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$base" ]; then
    base="$(git merge-base HEAD origin/main 2>/dev/null || git rev-parse HEAD~1)"
fi

SCHEME_FILE="Nyx.xcodeproj/xcshareddata/xcschemes/Nyx.xcscheme"

# Prints the affected bundles, one per line, then a line `HOST` when the host tests should run.
# `--all` is every testable of the scheme except the UI tests.
affected() {
    python3 -I - "$REPO_ROOT" "$SCHEME_FILE" "$run_all" "$base" <<'PY'
import json, os, re, subprocess, sys

root, scheme, run_all, base = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4]
PACKAGES = ["NyxCore", "NyxLogic", "NyxKit", "NaviaBindings"]

scheme_text = open(os.path.join(root, scheme)).read()
bundles = [m for m in re.findall(r'BlueprintName = "(\w+Tests)"', scheme_text) if m != "NyxUITests"]
bundles = list(dict.fromkeys(bundles))

def weight(name):
    count = 0
    for pkg in PACKAGES:
        folder = os.path.join(root, "Packages", pkg, "Tests", name)
        for base, _, files in os.walk(folder):
            for file in files:
                if file.endswith(".swift"):
                    with open(os.path.join(base, file), errors="ignore") as source:
                        count += source.read().count("@Test")
    return count

def out(selected, host):
    for name in sorted((b for b in bundles if b in selected), key=weight, reverse=True):
        print(name)
    if host:
        print("HOST")

if run_all:
    out(set(bundles), True)
    sys.exit(0)

def git(*args):
    return subprocess.run(["git", *args], cwd=root, capture_output=True, text=True, check=True).stdout

changed = set(git("diff", "--name-only", base).split())
changed |= set(git("ls-files", "--others", "--exclude-standard").split())
if not changed:
    sys.exit(0)

# One node per target: (package, name) with its folder, its dependencies and its kind.
nodes, products = {}, {}
for pkg in PACKAGES:
    folder = os.path.join(root, "Packages", pkg)
    dump = json.loads(subprocess.run(["swift", "package", "dump-package"], cwd=folder,
                                     capture_output=True, text=True, check=True).stdout)
    for p in dump["products"]:
        products[(pkg, p["name"])] = p["targets"]
    for t in dump["targets"]:
        if t["type"] == "binary":
            continue
        sub = "Tests" if t["type"] == "test" else "Sources"
        path = t.get("path") or f"{sub}/{t['name']}"
        nodes[(pkg, t["name"])] = {
            "dir": os.path.normpath(f"Packages/{pkg}/{path}"),
            "test": t["type"] == "test", "deps": t["dependencies"], "pkg": pkg}

def resolve(pkg, dep):
    """The nodes one dependency entry of a target in `pkg` stands for, and the outside package."""
    (kind, val), = dep.items()
    if kind == "target":
        return [(pkg, val[0])], None
    if kind == "byName":
        if (pkg, val[0]) in nodes:
            return [(pkg, val[0])], None
        return [], val[0]
    name, owner = val[0], val[1]
    if owner in PACKAGES:
        return [(owner, t) for t in products.get((owner, name), [name]) if (owner, t) in nodes], None
    return [], owner

depends_on, outside = {}, {}
for key, node in nodes.items():
    depends_on[key], outside[key] = set(), set()
    for dep in node["deps"]:
        hit, other = resolve(node["pkg"], dep)
        depends_on[key].update(hit)
        if other:
            outside[key].add(other.lower())

def owner_of(path):
    best = None
    for key, node in nodes.items():
        d = node["dir"]
        if (path == d or path.startswith(d + "/")) and (best is None or len(d) > len(nodes[best]["dir"])):
            best = key
    return best

everything = ("Nyx.xcodeproj/", "Config/", "Vendor/Navia/", "navia.lock")
seeds, run_everything = set(), False
for path in changed:
    if path.startswith(everything):
        run_everything = True
        continue
    if path.endswith("Package.swift") or path.endswith("Package.resolved"):
        parts = path.split("/")
        if len(parts) == 3 and parts[0] == "Packages" and parts[1] in PACKAGES:
            seeds.update(k for k in nodes if k[0] == parts[1])
            continue
    key = owner_of(path)
    if key:
        seeds.add(key)
        continue
    parts = path.split("/")
    if parts[0] == "Packages" and len(parts) > 2 and parts[1] not in PACKAGES:
        names = {p.lower() for p in parts[1:-1]}
        seeds.update(k for k, o in outside.items() if o & names)
    elif parts[0] == "Packages" and len(parts) > 2 and parts[1] in PACKAGES and len(parts) == 3:
        seeds.update(k for k in nodes if k[0] == parts[1])

if run_everything:
    out(set(bundles), True)
    sys.exit(0)

closure, queue = set(seeds), list(seeds)
while queue:
    current = queue.pop()
    for key, deps in depends_on.items():
        if current in deps and key not in closure:
            closure.add(key)
            queue.append(key)

selected = {k[1] for k in closure if nodes[k]["test"]}
out(selected, any(k[0] in ("NyxCore", "NyxLogic") for k in seeds))
PY
}

result="$(affected)"
host=0
bundles=()
while IFS= read -r line; do
    [ -z "$line" ] && continue
    if [ "$line" = "HOST" ]; then host=1; else bundles+=("$line"); fi
done <<< "$result"
[ "$run_host" -eq 0 ] && host=0

if [ ${#bundles[@]} -eq 0 ] && [ "$host" -eq 0 ]; then
    echo "No unit test bundle is affected by the change since $base."
    exit 0
fi
echo "Affected bundles (${#bundles[@]}): ${bundles[*]:-none}"
[ "$host" -eq 1 ] && echo "Host tests: yes"
[ "$list_only" -eq 1 ] && exit 0

status=0
if [ "$host" -eq 1 ]; then
    "$SCRIPT_DIR/test-host.sh" || status=1
fi

if [ ${#bundles[@]} -gt 0 ]; then
    workers="${NYX_WORKERS:-4}"
    [ "$workers" -gt ${#bundles[@]} ] && workers=${#bundles[@]}
    extra=()
    [ -n "${NYX_DERIVED_DATA:-}" ] && extra+=(-derivedDataPath "$NYX_DERIVED_DATA")
    work="${NYX_RESULT_DIR:-$(mktemp -d)}"
    mkdir -p "$work/queue" "$work/status"

    sims=()
    cleanup() {
        for sim in ${sims[@]+"${sims[@]}"}; do
            xcrun simctl shutdown "$sim" > /dev/null 2>&1 || true
            xcrun simctl delete "$sim" > /dev/null 2>&1 || true
        done
    }
    trap cleanup EXIT
    trap 'exit 130' INT TERM

    if [ -n "${NYX_SIM_IDS:-}" ]; then
        read -r -a given <<< "$NYX_SIM_IDS"
        workers=${#given[@]}
        [ "$workers" -gt ${#bundles[@]} ] && workers=${#bundles[@]}
        run_on=("${given[@]:0:$workers}")
    else
        device="${NYX_SIM_DEVICE:-iPhone 17}"
        device_type="$(xcrun simctl list devicetypes | sed -n "s/^$device (\\(.*\\))\$/\\1/p" | head -1)"
        runtime="$(xcrun simctl list runtimes -j | python3 -I -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["platform"] == "iOS"]
print(sorted(ios, key=lambda r: [int(n) for n in r["version"].split(".")])[-1]["identifier"])')"
        [ -n "$device_type" ] || { echo "no simulator device type named $device" >&2; exit 2; }
        for i in $(seq 1 "$workers"); do
            sims+=("$(xcrun simctl create "nyx-test-$$-$i" "$device_type" "$runtime")")
        done
        run_on=("${sims[@]}")
    fi
    for sim in "${run_on[@]}"; do xcrun simctl boot "$sim" > /dev/null 2>&1 || true; done

    started=$SECONDS
    xcodebuild build-for-testing -project Nyx.xcodeproj -scheme Nyx -destination "id=${run_on[0]}" \
        ${extra[@]+"${extra[@]}"} CODE_SIGN_IDENTITY=- ARCHS=arm64 -skip-testing:NyxUITests -quiet \
        > "$work/build.log" 2>&1 || { echo "Build failed, see $work/build.log" >&2; exit 1; }
    echo "Built in $((SECONDS - started)) s"

    n=0
    for bundle in "${bundles[@]}"; do
        n=$((n + 1))
        : > "$(printf '%s/queue/%02d-%s' "$work" "$n" "$bundle")"
    done

    worker() {
        local sim="$1" job name
        while true; do
            job="$(ls "$work/queue" | head -1)"
            [ -n "$job" ] || return 0
            mv "$work/queue/$job" "$work/status/$job.running" 2> /dev/null || continue
            name="${job#*-}"
            if xcodebuild test-without-building -project Nyx.xcodeproj -scheme Nyx \
                -destination "id=$sim" ${extra[@]+"${extra[@]}"} CODE_SIGN_IDENTITY=- ARCHS=arm64 \
                -skip-testing:NyxUITests "-only-testing:$name" -parallel-testing-enabled NO \
                -resultBundlePath "$work/$name.xcresult" > "$work/$name.log" 2>&1; then
                mv "$work/status/$job.running" "$work/status/$job.ok"
            else
                mv "$work/status/$job.running" "$work/status/$job.failed"
            fi
        done
    }

    for sim in "${run_on[@]}"; do worker "$sim" & done
    wait

    failed=0
    for marker in "$work"/status/*.failed; do
        [ -e "$marker" ] || continue
        failed=1
        name="$(basename "$marker" .failed)"; name="${name#*-}"
        echo "FAILED $name ($work/$name.xcresult)" >&2
        xcrun xcresulttool get test-results summary --path "$work/$name.xcresult" 2> /dev/null \
            | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
print("  ", d["totalTestCount"], "tests,", d["failedTests"], "failed")
for f in d.get("testFailures", [])[:10]:
    print("  ", f["testIdentifierString"], "-", f["failureText"][:120])
' >&2 || echo "   no result bundle, see $work/$name.log" >&2
    done
    [ "$failed" -eq 0 ] && echo "All ${#bundles[@]} bundles passed in $((SECONDS - started)) s (logs: $work)"
    [ "$failed" -eq 0 ] || status=1
fi
exit "$status"
