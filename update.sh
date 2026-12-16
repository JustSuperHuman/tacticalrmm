#!/usr/bin/env bash

SCRIPT_VERSION="164"
# This fork installs and updates from its own branch. Use amidaware/tacticalrmm and
# master to follow upstream instead.
TRMM_REPO='JustSuperHuman/tacticalrmm'
TRMM_BRANCH='remote-support'

YELLOW='\033[1;33m'
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'
SCRIPTS_DIR='/opt/trmm-community-scripts'
PYTHON_VER='3.12.13'
SETTINGS_FILE='/rmm/api/tacticalrmm/tacticalrmm/settings.py'
local_settings='/rmm/api/tacticalrmm/tacticalrmm/local_settings.py'
export DEBIAN_FRONTEND=noninteractive

fail() { echo "Update stopped: $*" >&2; exit 1; }

# Preflight runs before package changes or service stops. Never discard local patches.
force=false
check=false
target=''
while (( $# )); do
  case "$1" in
    --force) force=true ;;
    --check) check=true ;;
    --target)
      [[ "${2:-}" =~ ^[0-9a-f]{40}$ ]] || fail "pass the full, reviewed commit ID to --target"
      target=$2
      shift ;;
    *) fail "usage: bash update.sh [--check] [--force] [--target COMMIT]" ;;
  esac
  shift
done

this_script=$(readlink -f "$0") || fail "cannot locate updater"
cd /rmm || fail "missing /rmm"
pending="$(git rev-parse --absolute-git-dir)/update-in-progress"
current=$(git rev-parse --verify HEAD) || fail "cannot read /rmm HEAD"
git symbolic-ref -q HEAD >/dev/null || fail "check out the deployment branch first"
changes=$(git status --porcelain --untracked-files=normal) || fail "cannot check /rmm"
[[ -z "$changes" ]] || fail "preserve local changes in /rmm first (git status --short)"

if [[ -z "$target" ]]; then
  git fetch --no-tags "https://github.com/${TRMM_REPO}.git" "refs/heads/${TRMM_BRANCH}" || fail "cannot fetch the fork"
  target=$(git rev-parse --verify 'FETCH_HEAD^{commit}') || fail "missing fork tip"
  if [[ "$current" != "$target" ]] && git merge-base --is-ancestor "$target" "$current"; then
    echo "Local deployment $current includes fork $target."
    target=$current
  fi
fi
git merge-base --is-ancestor "$current" "$target" || fail "divergent history. Merge and test outside production, then use --target"
for path in dashboard-skin/{apply.sh,deploy.sh,skin.css,mark.webp} api/tacticalrmm/support/static/support/access.js; do
  git cat-file -e "$target:$path" || fail "target is missing $path"
done
for path in mesh-skin/apply.sh api/tacticalrmm/justconnect/__init__.py api/tacticalrmm/support/static/support/workspace.js; do
  if [[ -f "$path" ]]; then
    git cat-file -e "$target:$path" || fail "target would remove $path"
  fi
done

tmp=$(mktemp -d) || fail "cannot create working directory"
trap 'rm -rf -- "$tmp"' EXIT
TMP_SETTINGS="$tmp/settings.py"
git show "$target:${SETTINGS_FILE#/rmm/}" >"$TMP_SETTINGS" || fail "missing settings"
git show "$target:update.sh" >"$tmp/update.sh" || fail "missing updater"
bash -n "$tmp/update.sh" || fail "invalid updater"
grep -q 'bash /rmm/dashboard-skin/deploy.sh' "$tmp/update.sh" || fail "missing dashboard hook"
setting() {
  local value
  value=$(awk -F'"' -v key="$1" '$1 == key " = " {print $2}' "$2")
  [[ "$value" =~ ^[0-9]+([.][0-9]+)*$ ]] || fail "missing or invalid $1"
  echo "$value"
}
LATEST_TRMM_VER=$(setting TRMM_VERSION "$TMP_SETTINGS") || exit 1
CURRENT_TRMM_VER=$(setting TRMM_VERSION "$SETTINGS_FILE") || exit 1
LATEST_MESH_VER=$(setting MESH_VER "$TMP_SETTINGS") || exit 1
LATEST_PIP_VER=$(setting PIP_VER "$TMP_SETTINGS") || exit 1
NATS_SERVER_VER=$(setting NATS_SERVER_VER "$TMP_SETTINGS") || exit 1
CURRENT_PIP_VER=$(setting PIP_VER "$SETTINGS_FILE") || exit 1

echo "Installed: $CURRENT_TRMM_VER $current"
echo "Target:    $LATEST_TRMM_VER $target"
if [[ -f "$pending" ]]; then
  echo "A previous update did not finish. Run with --force to retry after reviewing the failure." >&2
  [[ "$force" == true ]] || exit 1
fi
if [[ "$current" == "$target" && "$force" != true ]]; then
  echo "Already on latest commit."
  exit 0
fi
git diff --stat "$current" "$target" || exit 1
if [[ "$check" == true ]]; then
  echo "Preflight passed. No changes applied."
  exit 0
fi
[[ $EUID -ne 0 ]] || fail "run as the installation user, not root"
ORIGUSER=$(sed -n 's/^User=//p' /etc/systemd/system/rmm.service)
[[ "$ORIGUSER" == "$USER" ]] || fail "run as the original installation user"

# Standalone copies also run the reviewed updater without rewriting tracked files.
if ! cmp -s "$this_script" "$tmp/update.sh"; then
  args=(--target "$target")
  if [[ "$force" == true ]]; then args+=(--force); fi
  bash "$tmp/update.sh" "${args[@]}"
  exit $?
fi
exec 9>"$pending.lock" || fail "cannot create update lock"
flock -n 9 || fail "another update is running"
sudo apt update || fail "apt update failed"

# Resolve repository errors while the existing services are still running.
if [[ ! -d "$SCRIPTS_DIR" ]]; then
  sudo mkdir -p "$SCRIPTS_DIR" && sudo chown "$USER:$USER" "$SCRIPTS_DIR" &&
    git clone https://github.com/amidaware/community-scripts.git "$SCRIPTS_DIR" || fail "cannot clone community scripts"
else
  [[ "$(git -C "$SCRIPTS_DIR" branch --show-current)" == main ]] || fail "unexpected community scripts branch"
  git -C "$SCRIPTS_DIR" fetch origin main || fail "cannot fetch community scripts"
  git -C "$SCRIPTS_DIR" merge --ff-only --no-overwrite-ignore FETCH_HEAD || fail "cannot fast-forward community scripts"
fi
[[ "$(git rev-parse HEAD)" == "$current" ]] || fail "deployment changed during update"
echo "$target" >"$pending" || fail "cannot record pending update"
git merge --ff-only --no-overwrite-ignore "$target" || fail "cannot fast-forward /rmm"

cls() {
  printf "\033c"
}

if [ ! -d /etc/apt/keyrings ]; then
  sudo mkdir -p /etc/apt/keyrings
fi

CHECK_NATS_LIMITNOFILE=$(grep LimitNOFILE /etc/systemd/system/nats.service)
if ! [[ $CHECK_NATS_LIMITNOFILE ]]; then

  sudo rm -f /etc/systemd/system/nats.service

  natsservice="$(
    cat <<EOF
[Unit]
Description=NATS Server
After=network.target

[Service]
PrivateTmp=true
Type=simple
ExecStart=/usr/local/bin/nats-server -c /rmm/api/tacticalrmm/nats-rmm.conf
ExecReload=/usr/bin/kill -s HUP \$MAINPID
ExecStop=/usr/bin/kill -s SIGINT \$MAINPID
User=${USER}
Group=www-data
Restart=always
RestartSec=5s
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
EOF
  )"
  echo "${natsservice}" | sudo tee /etc/systemd/system/nats.service >/dev/null
  sudo systemctl daemon-reload
fi

printf >&2 "${GREEN}Stopping celery and celerybeat services (this might take a while)...${NC}\n"
for i in celerybeat celery; do
  sudo systemctl stop ${i}
done

for i in nginx nats-api nats rmm daphne; do
  printf >&2 "${GREEN}Stopping ${i} service...${NC}\n"
  sudo systemctl stop ${i}
done

if ! grep -q V3 /etc/systemd/system/celery.service; then
  sudo rm -f /etc/systemd/system/celery.service

  celeryservice="$(
    cat <<EOF
[Unit]
Description=Celery Service V3
After=network.target redis-server.service postgresql.service
BindsTo=redis-server.service

[Service]
Type=forking
User=${USER}
Group=${USER}
EnvironmentFile=/etc/conf.d/celery.conf
WorkingDirectory=/rmm/api/tacticalrmm
ExecStart=/bin/sh -c '\${CELERY_BIN} -A \$CELERY_APP multi start \$CELERYD_NODES --pidfile=\${CELERYD_PID_FILE} --logfile=\${CELERYD_LOG_FILE} --loglevel="\${CELERYD_LOG_LEVEL}" \$CELERYD_OPTS'
ExecStop=/bin/sh -c '\${CELERY_BIN} multi stopwait \$CELERYD_NODES --pidfile=\${CELERYD_PID_FILE} --loglevel="\${CELERYD_LOG_LEVEL}"'
ExecReload=/bin/sh -c '\${CELERY_BIN} -A \$CELERY_APP multi restart \$CELERYD_NODES --pidfile=\${CELERYD_PID_FILE} --logfile=\${CELERYD_LOG_FILE} --loglevel="\${CELERYD_LOG_LEVEL}" \$CELERYD_OPTS'
Restart=always
RestartSec=15s
TimeoutStopSec=30

[Install]
WantedBy=multi-user.target redis-server.service
EOF
  )"
  echo "${celeryservice}" | sudo tee /etc/systemd/system/celery.service >/dev/null
  sudo systemctl daemon-reload
  sudo systemctl reenable celery.service
fi

if ! grep -q V5 /etc/systemd/system/celerybeat.service; then
  sudo rm -f /etc/systemd/system/celerybeat.service

  celerybeatservice="$(
    cat <<EOF
[Unit]
Description=Celery Beat Service V5
After=network.target redis-server.service postgresql.service
BindsTo=redis-server.service

[Service]
Type=simple
User=${USER}
Group=${USER}
EnvironmentFile=/etc/conf.d/celery.conf
WorkingDirectory=/rmm/api/tacticalrmm
ExecStart=/bin/sh -c '\${CELERY_BIN} -A \${CELERY_APP} beat --pidfile=\${CELERYBEAT_PID_FILE} --logfile=\${CELERYBEAT_LOG_FILE} --loglevel=\${CELERYD_LOG_LEVEL}'
ExecStartPre=rm -f /rmm/api/tacticalrmm/beat.pid
ExecStartPre=rm -f /rmm/api/tacticalrmm/celerybeat-schedule
Restart=always
RestartSec=10s
TimeoutStopSec=30

[Install]
WantedBy=multi-user.target redis-server.service
EOF
  )"
  echo "${celerybeatservice}" | sudo tee /etc/systemd/system/celerybeat.service >/dev/null
  sudo systemctl daemon-reload
  sudo systemctl reenable celerybeat.service
fi

# migrate daphne to uvicorn
if ! grep -q uvicorn /etc/systemd/system/daphne.service; then
  sudo rm -f /etc/systemd/system/daphne.service

  uviservice="$(
    cat <<EOF
[Unit]
Description=uvicorn daemon v1
After=network.target

[Service]
User=${USER}
Group=www-data
WorkingDirectory=/rmm/api/tacticalrmm
Environment="PATH=/rmm/api/env/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
ExecStart=/rmm/api/env/bin/uvicorn --uds /rmm/daphne.sock --forwarded-allow-ips='*' tacticalrmm.asgi:application
ExecStartPre=rm -f /rmm/daphne.sock
ExecStartPre=rm -f /rmm/daphne.sock.lock
Restart=always
RestartSec=3s

[Install]
WantedBy=multi-user.target
EOF
  )"
  echo "${uviservice}" | sudo tee /etc/systemd/system/daphne.service >/dev/null
  sudo systemctl daemon-reload
fi

osname=$(lsb_release -si)
osname=${osname^}
osname=$(echo "$osname" | tr '[A-Z]' '[a-z]')

if [[ "$osname" == "debian" && "$(lsb_release -sr | cut -d. -f1)" -eq 11 ]]; then
  printf >&2 "${YELLOW}WARNING: Debian 11 is end-of-life. Please plan a backup/restore to Debian 13 or Ubuntu 26.04.${NC}\n"
  printf >&2 "${YELLOW}https://docs.tacticalrmm.com/backup${NC}\n"
  printf >&2 "${YELLOW}https://docs.tacticalrmm.com/restore${NC}\n"
fi

# for weasyprint
if [[ "$osname" == "debian" ]]; then
  count=$(dpkg -l | grep -E "libpango-1.0-0|libpangoft2-1.0-0" | wc -l)
  if ! [ "$count" -eq 2 ]; then
    sudo apt install -y libpango-1.0-0 libpangoft2-1.0-0
  fi
elif [[ "$osname" == "ubuntu" ]]; then
  count=$(dpkg -l | grep -E "libpango-1.0-0|libharfbuzz0b|libpangoft2-1.0-0" | wc -l)
  if ! [ "$count" -eq 3 ]; then
    sudo apt install -y libpango-1.0-0 libharfbuzz0b libpangoft2-1.0-0
  fi
fi

# lets weasyprint subset fonts with harfbuzz instead of fonttools (not packaged on older distros)
if ! dpkg -l | grep -q "^ii  libharfbuzz-subset0" && apt-cache show libharfbuzz-subset0 >/dev/null 2>&1; then
  sudo apt install -y libharfbuzz-subset0
fi

codename=$(lsb_release -sc)

# refresh an armored key in place. only replaces the existing file if the download is valid
refresh_asc_key() {
  local tmpkey
  tmpkey=$(mktemp)
  if curl -fsSL "$1" >"$tmpkey" && grep -q "BEGIN PGP PUBLIC KEY BLOCK" "$tmpkey"; then
    sudo install -m 644 "$tmpkey" "$2"
  else
    printf >&2 "${YELLOW}Warning: could not refresh $2 from $1, keeping existing key${NC}\n"
  fi
  rm -f "$tmpkey"
}

if [ -f /etc/apt/sources.list.d/nginx.sources ]; then
  # deb822 layout (Debian 13 / Ubuntu 26.04 installs): keep the armored key fresh
  refresh_asc_key https://nginx.org/keys/nginx_signing.key /etc/apt/keyrings/nginx.asc

  if [ -f /etc/apt/sources.list.d/nodesource.sources ] && [ -f /etc/apt/keyrings/nodesource.asc ]; then
    refresh_asc_key https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key /etc/apt/keyrings/nodesource.asc
  fi
elif [ ! -f /etc/apt/sources.list.d/nginx.list ]; then
  # legacy layout, repo missing entirely
  nginxrepo="$(
    cat <<EOF
deb [signed-by=/etc/apt/keyrings/nginx-archive-keyring.gpg] http://nginx.org/packages/$osname $codename nginx
EOF
  )"
  echo "${nginxrepo}" | sudo tee /etc/apt/sources.list.d/nginx.list >/dev/null
  wget -qO - https://nginx.org/keys/nginx_signing.key | sudo gpg --dearmor -o /etc/apt/keyrings/nginx-archive-keyring.gpg
  sudo apt update
  sudo apt install -y nginx
fi

# legacy layout: only refresh when the dearmored key has actually expired (deb822 installs are refreshed above)
if [ -f /etc/apt/keyrings/nginx-archive-keyring.gpg ]; then
  NGINX_KEY_EXPIRED=$(gpg --dry-run --quiet --no-keyring --import --import-options import-show /etc/apt/keyrings/nginx-archive-keyring.gpg | grep -B 1 573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62 | grep expired)
  if [[ $NGINX_KEY_EXPIRED ]]; then
    sudo rm -f /etc/apt/keyrings/nginx-archive-keyring.gpg
    wget -qO - https://nginx.org/keys/nginx_signing.key | sudo gpg --dearmor -o /etc/apt/keyrings/nginx-archive-keyring.gpg
    sudo apt update
  fi
fi

nginxdefaultconf='/etc/nginx/nginx.conf'
CHECK_NGINX_WORKER_CONN=$(grep "worker_connections 4096" $nginxdefaultconf)
if ! [[ $CHECK_NGINX_WORKER_CONN ]]; then
  printf >&2 "${GREEN}Changing nginx worker connections to 4096${NC}\n"
  sudo sed -i 's/worker_connections.*/worker_connections 4096;/g' $nginxdefaultconf
fi

CHECK_NGINX_NOLIMIT=$(grep "worker_rlimit_nofile 1000000" $nginxdefaultconf)
if ! [[ $CHECK_NGINX_NOLIMIT ]]; then
  sudo sed -i '/worker_rlimit_nofile.*/d' $nginxdefaultconf
  printf >&2 "${GREEN}Increasing nginx open file limit${NC}\n"
  sudo sed -i '1s/^/worker_rlimit_nofile 1000000;\
/' $nginxdefaultconf
fi

sudo sed -i 's/# server_names_hash_bucket_size.*/server_names_hash_bucket_size 256;/g' $nginxdefaultconf

CHECK_NGINX_SITESENABLED=$(grep "sites-enabled" $nginxdefaultconf)
if ! [[ $CHECK_NGINX_SITESENABLED ]]; then
  printf >&2 "${GREEN}Fixing nginx config${NC}\n"
  nginxconf="$(
    cat <<EOF
worker_rlimit_nofile 1000000;
user www-data;
worker_processes auto;
pid /run/nginx.pid;
include /etc/nginx/modules-enabled/*.conf;

events {
        worker_connections 4096;
}

http {
        sendfile on;
        tcp_nopush on;
        types_hash_max_size 2048;
        server_names_hash_bucket_size 256;
        include /etc/nginx/mime.types;
        default_type application/octet-stream;
        ssl_protocols TLSv1.2 TLSv1.3;
        ssl_prefer_server_ciphers on;
        access_log /var/log/nginx/access.log;
        error_log /var/log/nginx/error.log;
        gzip on;
        include /etc/nginx/conf.d/*.conf;
        include /etc/nginx/sites-enabled/*;
}
EOF
  )"
  echo "${nginxconf}" | sudo tee $nginxdefaultconf >/dev/null
fi

if ! sudo nginx -t >/dev/null 2>&1; then
  sudo nginx -t
  echo -ne "\n"
  echo -ne "${RED}You have syntax errors in your nginx configs. See errors above. Please fix them and re-run this script.${NC}\n"
  echo -ne "${RED}Aborting...${NC}\n"
  exit 1
fi

sudo apt install -y wixl msitools g++-mingw-w64-i686

HAS_PY312=$(python3.12 --version | grep ${PYTHON_VER})
if ! [[ $HAS_PY312 ]]; then
  printf >&2 "${GREEN}Updating to ${PYTHON_VER}${NC}\n"
  sudo apt install -y build-essential zlib1g-dev libncurses-dev libgdbm-dev libnss3-dev libssl-dev libreadline-dev libffi-dev libsqlite3-dev libbz2-dev
  numprocs=$(nproc)
  cd ~
  wget https://www.python.org/ftp/python/${PYTHON_VER}/Python-${PYTHON_VER}.tgz
  tar -xf Python-${PYTHON_VER}.tgz
  cd Python-${PYTHON_VER}
  ./configure --enable-optimizations
  make -j $numprocs
  sudo make altinstall
  cd ~
  sudo rm -rf Python-${PYTHON_VER} Python-${PYTHON_VER}.tgz
fi

arch=$(uname -m)
nats_server='/usr/local/bin/nats-server'

HAS_LATEST_NATS=$(/usr/local/bin/nats-server -version | grep "${NATS_SERVER_VER}")
if ! [[ $HAS_LATEST_NATS ]]; then
  printf >&2 "${GREEN}Updating nats to v${NATS_SERVER_VER}${NC}\n"
  nats_tmp=$(mktemp -d -t nats-XXXXXXXXXX)
  if [ "$arch" = "x86_64" ]; then
    natsarch='amd64'
  else
    natsarch='arm64'
  fi
  wget https://github.com/nats-io/nats-server/releases/download/v${NATS_SERVER_VER}/nats-server-v${NATS_SERVER_VER}-linux-${natsarch}.tar.gz -P ${nats_tmp}
  tar -xzf ${nats_tmp}/nats-server-v${NATS_SERVER_VER}-linux-${natsarch}.tar.gz -C ${nats_tmp}
  sudo rm -f $nats_server
  sudo mv ${nats_tmp}/nats-server-v${NATS_SERVER_VER}-linux-${natsarch}/nats-server /usr/local/bin/
  sudo chmod +x $nats_server
  sudo chown ${USER}:${USER} $nats_server
  rm -rf ${nats_tmp}
fi

if [ -d ~/.npm ]; then
  sudo rm -rf ~/.npm
fi

if [ -d ~/.cache ]; then
  sudo rm -rf ~/.cache
fi

if [ -d ~/.config ]; then
  sudo chown -R $USER:$USER ~/.config
fi

NODE_MAJOR=24

reinstall_nodejs() {
  printf >&2 "${YELLOW}Node.js/npm is too old, missing or broken, reinstalling from NodeSource${NC}\n"
  sudo systemctl stop meshcentral

  sudo apt remove -y nodejs npm
  sudo rm -rf /usr/lib/node_modules
  sudo rm -f /etc/apt/sources.list.d/nodesource.list /etc/apt/sources.list.d/nodesource.sources
  sudo rm -f /etc/apt/keyrings/nodesource.gpg /etc/apt/keyrings/nodesource.asc /usr/share/keyrings/nodesource.gpg
  sudo mkdir -p /etc/apt/keyrings

  local relno fullrelno
  relno=$(lsb_release -sr | cut -d. -f1)
  fullrelno=$(lsb_release -sr)

  if [[ "$osname" == "debian" && "$relno" -ge 13 ]] || [[ "$osname" == "ubuntu" && "$fullrelno" == "26.04" ]]; then
    nodekey='/etc/apt/keyrings/nodesource.asc'
    if ! curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | sudo tee "$nodekey" >/dev/null ||
      ! grep -q "BEGIN PGP PUBLIC KEY BLOCK" "$nodekey"; then
      printf >&2 "${RED}ERROR: failed to download the NodeSource signing key${NC}\n"
      exit 1
    fi
  else
    # older apt can't read armored keys in Signed-By, so dearmor
    nodekey='/etc/apt/keyrings/nodesource.gpg'
    if ! command -v gpg >/dev/null; then
      sudo apt install -y gnupg
    fi
    if ! curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | sudo gpg --dearmor --yes -o "$nodekey"; then
      printf >&2 "${RED}ERROR: failed to download the NodeSource signing key${NC}\n"
      exit 1
    fi
  fi
  sudo chmod 644 "$nodekey"

  noderepo="$(
    cat <<EOF
Types: deb
URIs: https://deb.nodesource.com/node_${NODE_MAJOR}.x
Suites: nodistro
Components: main
Signed-By: ${nodekey}
EOF
  )"
  echo "${noderepo}" | sudo tee /etc/apt/sources.list.d/nodesource.sources >/dev/null

  sudo apt update
  sudo apt install -y nodejs
  sudo npm install -g npm

  sudo chown ${USER}:${USER} -R /meshcentral
  cd /meshcentral
  rm -rf node_modules/ package-lock.json
  npm install
  sudo systemctl start nginx
  sleep 1
  sudo systemctl start meshcentral
}

if ! command -v npm >/dev/null || ! node -v >/dev/null 2>&1; then
  reinstall_nodejs
elif [ "$(node -p 'process.versions.node.split(".")[0]')" -le 20 ]; then
  reinstall_nodejs
fi

sudo npm install -g npm

# disable compression if set to fix some mesh issues
mesh_cfg='/meshcentral/meshcentral-data/config.json'

check_jq_filter='
( .settings // {} ) |
to_entries |
map(
    select((.key | ascii_downcase) | IN("compression", "wscompression", "agentwscompression"))
) |
all(.value == false)
'

apply_jq_filter='
.settings |= (
    with_entries(
        if ((.key | ascii_downcase) | IN("compression", "wscompression", "agentwscompression")) then
            .value = false
        else
            .
        end
    )
)
'

if ! command -v jq >/dev/null; then
  echo "installing jq"
  sudo apt-get install -y jq >/dev/null
fi

if command -v jq >/dev/null; then
  if ! jq -e "$check_jq_filter" "$mesh_cfg" >/dev/null; then
    echo "Disabling mesh compression"
    # backup to homedir first
    cp "$mesh_cfg" ~/meshcfg-$(date "+%Y%m%dT%H%M%S").bak
    mesh_tmp=$(mktemp)
    if jq "$apply_jq_filter" "$mesh_cfg" >"$mesh_tmp"; then
      if [ -s "$mesh_tmp" ]; then
        mv "$mesh_tmp" "$mesh_cfg"
      fi
    fi
    rm -f "$mesh_tmp"
  fi
fi

if command -v jq >/dev/null; then
  cp "$mesh_cfg" ~/meshcfg${CURRENT_TRMM_VER}-$(date "+%Y%m%dT%H%M%S").bak
  mesh_tmp2=$(mktemp)
  if jq '.settings.autoBackup = false' "$mesh_cfg" >"$mesh_tmp2" && [ -s "$mesh_tmp2" ]; then
    mv "$mesh_tmp2" "$mesh_cfg"
  fi
fi

CURRENT_MESH_VER=$(cd /meshcentral/node_modules/meshcentral && node -p -e "require('./package.json').version")
if [[ "${CURRENT_MESH_VER}" != "${LATEST_MESH_VER}" ]] || [[ "$force" = true ]]; then
  printf >&2 "${GREEN}Updating meshcentral from ${CURRENT_MESH_VER} to ${LATEST_MESH_VER}${NC}\n"
  sudo systemctl stop meshcentral
  sudo chown ${USER}:${USER} -R /meshcentral
  cd /meshcentral
  rm -rf node_modules/ package.json package-lock.json
  mesh_pkg="$(
    cat <<EOF
{
  "dependencies": {
    "archiver": "7.0.1",
    "meshcentral": "${LATEST_MESH_VER}",
    "otplib": "13.4.1",
    "pg": "8.16.3"
  }
}
EOF
  )"
  echo "${mesh_pkg}" >/meshcentral/package.json
  npm install
  sudo systemctl start nginx
  sleep 1
  sudo systemctl start meshcentral
fi

SETUPTOOLS_VER=$(grep "^SETUPTOOLS_VER" "$SETTINGS_FILE" | awk -F'[= "]' '{print $5}')
WHEEL_VER=$(grep "^WHEEL_VER" "$SETTINGS_FILE" | awk -F'[= "]' '{print $5}')

sudo chown ${USER}:${USER} -R /rmm
sudo chown ${USER}:${USER} -R ${SCRIPTS_DIR}
sudo chown ${USER}:${USER} /var/log/celery
sudo chown ${USER}:${USER} -R /etc/conf.d/
sudo chown ${USER}:${USER} -R /etc/letsencrypt

if [ -d /rmmbackups ]; then
  sudo chown ${USER}:${USER} -R /rmmbackups
fi

CHECK_CELERY_CONFIG=$(grep "soft-time-limit" /etc/conf.d/celery.conf)
if ! [[ $CHECK_CELERY_CONFIG ]]; then
  sed -i 's/CELERYD_OPTS=.*/CELERYD_OPTS="--time-limit=14400 --soft-time-limit=14100 --autoscale=10,4"/g' /etc/conf.d/celery.conf
fi

CHECK_ADMIN_ENABLED=$(grep ADMIN_ENABLED $local_settings)
if ! [[ $CHECK_ADMIN_ENABLED ]]; then
  adminenabled="$(
    cat <<EOF
ADMIN_ENABLED = False
EOF
  )"
  echo "${adminenabled}" | tee --append $local_settings >/dev/null
fi

if [ "$arch" = "x86_64" ]; then
  natsapi='nats-api'
else
  natsapi='nats-api-arm64'
fi

nats_api='/usr/local/bin/nats-api'
sudo cp /rmm/natsapi/bin/${natsapi} $nats_api
sudo chown ${USER}:${USER} $nats_api
sudo chmod +x $nats_api

if [[ "${CURRENT_PIP_VER}" != "${LATEST_PIP_VER}" ]] || [[ "$force" = true ]]; then
  rm -rf /rmm/api/env
  cd /rmm/api
  python3.12 -m venv env
  source /rmm/api/env/bin/activate
  cd /rmm/api/tacticalrmm
  pip install --no-cache-dir pip==25.1
  pip install --no-cache-dir setuptools==${SETUPTOOLS_VER} wheel==${WHEEL_VER}
  pip install --no-cache-dir -r requirements.txt
else
  source /rmm/api/env/bin/activate
  cd /rmm/api/tacticalrmm
  pip install -r requirements.txt
fi

if [ ! -d /opt/tactical/reporting/assets ]; then
  sudo mkdir -p /opt/tactical/reporting/assets
fi

if [ ! -d /opt/tactical/reporting/schemas ]; then
  sudo mkdir /opt/tactical/reporting/schemas
fi

sed -i '/^REDIS_HOST/d' $local_settings

sudo chown -R ${USER}:${USER} /opt/tactical

python manage.py pre_update_tasks
celery -A tacticalrmm purge -f
printf >&2 "${GREEN}Running database migrations (this might take a long time)...${NC}\n"
python manage.py migrate
python manage.py generate_json_schemas
python manage.py delete_tokens
python manage.py collectstatic --no-input
python manage.py reload_nats
python manage.py load_chocos
python manage.py create_installer_user
python manage.py create_natsapi_conf
python manage.py create_uwsgi_conf
python manage.py clear_redis_celery_locks
python manage.py post_update_tasks
echo "Running management commands...please wait..."
API=$(python manage.py get_config api)
FRONTEND=$(python manage.py get_config webdomain)
MESHDOMAIN=$(python manage.py get_config meshdomain)
WEBTAR_URL=$(python manage.py get_webtar_url)
CERT_PUB_KEY=$(python manage.py get_config certfile)
CERT_PRIV_KEY=$(python manage.py get_config keyfile)
deactivate

if grep -q manage_etc_hosts /etc/hosts; then
  sudo sed -i '/manage_etc_hosts: true/d' /etc/cloud/cloud.cfg >/dev/null
  if ! grep -q "manage_etc_hosts: false" /etc/cloud/cloud.cfg; then
    echo -e "\nmanage_etc_hosts: false" | sudo tee --append /etc/cloud/cloud.cfg >/dev/null
    sudo systemctl restart cloud-init >/dev/null 2>&1
  fi
fi

for i in rmm frontend meshcentral; do
  conf="/etc/nginx/sites-enabled/${i}.conf"
  if grep -q "ssl_stapling" "$conf"; then
    # backup to homedir first
    cp "$conf" ~/${i}.nginx.bak.v1.2.0
    sudo sed -i '/ssl_stapling/d' "$conf"
  fi
done

CHECK_HOSTS=$(grep 127.0.1.1 /etc/hosts | grep "$API" | grep "$FRONTEND" | grep "$MESHDOMAIN")
HAS_11=$(grep 127.0.1.1 /etc/hosts)

if ! [[ $CHECK_HOSTS ]]; then
  if [[ $HAS_11 ]]; then
    sudo sed -i "/127.0.1.1/s/$/ ${API} ${FRONTEND} ${MESHDOMAIN}/" /etc/hosts
  else
    echo "127.0.1.1 ${API} ${FRONTEND} ${MESHDOMAIN}" | sudo tee --append /etc/hosts >/dev/null
  fi
fi

if [ -d /rmm/web ]; then
  rm -rf /rmm/web
fi

# Start services even if a bad frontend release forces us to keep the prior build.
ui_status=0
bash /rmm/dashboard-skin/deploy.sh "$WEBTAR_URL" "$API" || ui_status=$?

for i in nats nats-api rmm daphne celery celerybeat nginx; do
  printf >&2 "${GREEN}Starting ${i} service${NC}\n"
  sudo systemctl start ${i}
done

sudo systemctl reload nginx || fail "nginx reload failed"
if (( ui_status != 0 )); then
  echo "Dashboard or viewer deployment failed. Check /var/www/rmm/dist and dist.previous." >&2
  exit "$ui_status"
fi
for svc in nats nats-api rmm daphne celery celerybeat nginx meshcentral; do
  systemctl is-active --quiet "$svc" || fail "$svc is not active"
done
/rmm/api/env/bin/python manage.py check || fail "Django check failed"
/rmm/api/env/bin/python manage.py migrate --check || fail "pending migrations"
/rmm/api/env/bin/python -m pip check || fail "dependency check failed"
rm -f "$pending" || fail "cannot clear update marker"
printf >&2 "${GREEN}Update finished!${NC}\n"
