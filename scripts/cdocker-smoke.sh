#!/usr/bin/env bash
set -Eeuo pipefail

image="${1:-localhost/deepseek-harness:0.2.3-alpha.2-r1-cdocker}"
expected_version="${2:-0.2.3-alpha.2}"
expected_pnpm_version="${3:-10.15.1}"
smoke_port="${DSH_SMOKE_PORT:-13080}"
suffix="${RANDOM}-$$"
container="dsh-cdocker-smoke-${suffix}"
vol_home="dsh-cdocker-smoke-home-${suffix}"
vol_ws="dsh-cdocker-smoke-ws-${suffix}"
cookie_jar="$(mktemp "${TMPDIR:-/tmp}/dsh-cdocker-smoke-cookie.XXXXXX")"

cleanup() {
  local exit_code=$?
  if [[ "${exit_code}" -ne 0 ]]; then
    echo "--- container logs (${container}) ---" >&2
    cdocker logs "${container}" >&2 || true
    echo "--- end logs ---" >&2
  fi
  rm -f "${cookie_jar}"
  cdocker rm -f "${container}" >/dev/null 2>&1 || true
  cdocker volume rm "${vol_home}" >/dev/null 2>&1 || true
  cdocker volume rm "${vol_ws}" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

echo "[1/7] Starting detached dsh web container (${container}) on 127.0.0.1:${smoke_port}..."
cdocker volume create "${vol_home}" >/dev/null
cdocker volume create "${vol_ws}" >/dev/null

cdocker run -d \
  --name "${container}" \
  -p "127.0.0.1:${smoke_port}:${smoke_port}" \
  -v "${vol_home}:/home/node/.dsh" \
  -v "${vol_ws}:/workspace" \
  -e "DSH_WEB_RELAY_DISABLED=1" \
  -e "DSH_DESKTOP_ENABLED=0" \
  -e "DSH_BROWSER_USE_ENABLED=0" \
  "${image}" \
  web --patch /opt/deepseek-harness/web.cordis.patch.yml --no-open --port "${smoke_port}" >/dev/null

# Wait briefly for detached namespace holder and dsh web bootstrap
sleep 2

echo "[2/7] Checking dsh, pnpm, and node versions inside running container..."
actual_version="$(cdocker exec -u node "${container}" /usr/local/bin/dsh --version | tr -d '\r\n')"
if [[ "${actual_version}" != "${expected_version}" ]]; then
  echo "expected dsh ${expected_version}, got ${actual_version}" >&2
  exit 1
fi
actual_pnpm_version="$(cdocker exec -u node "${container}" /usr/local/bin/pnpm --version | tr -d '\r\n')"
if [[ "${actual_pnpm_version}" != "${expected_pnpm_version}" ]]; then
  echo "expected pnpm ${expected_pnpm_version}, got ${actual_pnpm_version}" >&2
  exit 1
fi
actual_node_version="$(cdocker exec -u node "${container}" /usr/local/bin/node --version | tr -d '\r\n')"
if [[ "${actual_node_version}" != v24.22.3 ]]; then
  echo "expected pinned Node.js v24.22.3, got ${actual_node_version}" >&2
  exit 1
fi

echo "[3/7] Checking Debian trixie, glibc 2.41, and essential CLI tools..."
runtime_contract="$(cdocker exec -u node "${container}" /bin/sh -ec '
  export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  . /etc/os-release
  if [ "${VERSION_CODENAME:-}" != trixie ]; then
    echo "expected Debian trixie, got ${VERSION_CODENAME:-unknown}" >&2
    exit 1
  fi
  libc_version="$(getconf GNU_LIBC_VERSION)"
  if [ "${libc_version}" != "glibc 2.41" ]; then
    echo "expected glibc 2.41, got ${libc_version}" >&2
    exit 1
  fi
  for command_name in bash curl file git jq less python3 rg rsync ssh tar unzip wget xz zip; do
    if ! command -v "${command_name}" >/dev/null 2>&1; then
      echo "required coding-agent command is missing: ${command_name}" >&2
      exit 1
    fi
  done
  printf "debian=%s libc=%s tools=ok" "${VERSION_CODENAME}" "${libc_version}"
' | tr -d '\r\n')"
echo "      ${runtime_contract}"

echo "[4/7] Checking Cordis Web patch dump-config..."
config="$(cdocker exec -u node "${container}" /usr/local/bin/dsh web --patch /opt/deepseek-harness/web.cordis.patch.yml --dump-config)"
if [[ "${config}" != *"host: 127.0.0.1"* && "${config}" != *"host: '127.0.0.1'"* ]]; then
  echo "container Web patch must retain the upstream loopback listener" >&2
  exit 1
fi

echo "[5/7] Checking native node-pty spawn on ARM64..."
cdocker exec -u node "${container}" /usr/local/bin/node -e '
  const pty = require("/usr/local/lib/node_modules/@deepseek-ai/dsh/node_modules/node-pty")
  let output = ""
  const child = pty.spawn("/bin/sh", ["-lc", "printf PTY_OK"], {
    name: "xterm", cols: 80, rows: 24, cwd: "/workspace", env: process.env,
  })
  child.onData(data => { output += data })
  child.onExit(event => {
    if (event.exitCode !== 0 || output !== "PTY_OK") process.exit(1)
  })
'

echo "[6/7] Verifying Android shields (/system, /data) and UID 1000 volume writes..."
shield_sys="$(cdocker exec "${container}" /bin/sh -c 'ls -A /system 2>/dev/null || true' | tr -d '[:space:]')"
shield_data="$(cdocker exec "${container}" /bin/sh -c 'ls -A /data 2>/dev/null || true' | tr -d '[:space:]')"
if [[ -n "${shield_sys}" || -n "${shield_data}" ]]; then
  echo "Android shield verification failed: /system='${shield_sys}' /data='${shield_data}'" >&2
  exit 1
fi

cdocker exec -u node "${container}" /bin/sh -ec '
  test "$(id -u)" = "1000"
  touch /home/node/.dsh/.smoke-write-test /workspace/.smoke-write-test
  rm -f /home/node/.dsh/.smoke-write-test /workspace/.smoke-write-test
'

echo "[7/7] Verifying live dsh web on 127.0.0.1:${smoke_port} (401 -> token -> 200 cookie auth)..."
ready=0
for attempt in $(seq 1 40); do
  unauth_status="$(curl --silent --output /dev/null --write-out '%{http_code}' "http://127.0.0.1:${smoke_port}/" || true)"
  launch_token="$(cdocker logs "${container}" 2>&1 \
    | sed -n 's#^dsh web: http://127\.0\.0\.1:[0-9][0-9]*/?token=\([^ ]*\).*#\1#p' \
    | tail -n 1)"
  if [[ "${unauth_status}" == "401" && -n "${launch_token}" ]]; then
    auth_status="$(curl --silent --location \
      --cookie-jar "${cookie_jar}" \
      --cookie "${cookie_jar}" \
      --output /dev/null \
      --write-out '%{http_code}' \
      "http://127.0.0.1:${smoke_port}/?token=${launch_token}" || true)"
    if [[ "${auth_status}" == "200" ]]; then
      ready=1
      break
    fi
  fi
  sleep 1
done

if [[ "${ready}" != "1" ]]; then
  echo "Web endpoint did not become ready on 127.0.0.1:${smoke_port} within 40 seconds:" >&2
  cdocker logs "${container}" >&2 || true
  exit 1
fi

echo "cdocker smoke test PASSED for ${image} (dsh=${expected_version}, pnpm=${expected_pnpm_version}, ${runtime_contract}, pty=ok, shields=ok, uid1000-volumes=ok, auth=200 on 127.0.0.1:${smoke_port})"
