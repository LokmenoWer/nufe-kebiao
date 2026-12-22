#!/usr/bin/env bash
# 在 Ubuntu 节点的独立发布目录以 root 运行，详见 README。不要复制主站的 .env 或 data。
set -euo pipefail
cd "$(dirname "$0")/.."
dir=/opt/nufe-kebiao-node
bridge=/var/lib/kebiao-bridge
if [[ $EUID != 0 || ! -f app/node_server.py || -f .env ]]; then
  echo "请在节点的临时发布目录中执行，目录中不能包含 .env。" >&2
  exit 1
fi
if [[ ! -f "$dir/.env" && ! -f bridge.pub ]]; then
  echo "首次安装需先放入主站的专用 SSH 公钥 bridge.pub" >&2
  exit 1
fi
id kebiao-node >/dev/null 2>&1 || useradd -r -U -d "$dir" -s /usr/sbin/nologin kebiao-node
id kebiao-bridge >/dev/null 2>&1 || useradd -r -U -d "$bridge" -s /usr/sbin/nologin kebiao-bridge
install -d -m 755 "$dir" "$bridge" "$bridge/.ssh"
install -d -o kebiao-node -g kebiao-node -m 700 "$dir/data"
if [[ -f bridge.pub ]]; then
  read -r type key _ < bridge.pub
  [[ "$type" == ssh-ed25519 && "$key" =~ ^[a-zA-Z0-9+/=]+$ ]]
  ssh-keygen -lf bridge.pub >/dev/null
  allow="restrict,port-forwarding,permitopen=\"jwxt.nufe.edu.cn:443\",permitopen=\"authserver.nufe.edu.cn:443\",permitopen=\"127.0.0.1:18971\""
  if [[ -n "${MAIN_IP:-}" ]]; then
    [[ "$MAIN_IP" =~ ^[0-9.]+$ ]]
    allow="from=\"$MAIN_IP\",$allow"
  fi
  printf '%s %s %s\n' "$allow" "$type" "$key" > "$bridge/.ssh/authorized_keys"
  chmod 644 "$bridge/.ssh/authorized_keys"
fi
if [[ ! -f "$dir/.env" ]]; then
  (umask 077
   cat > "$dir/.env" <<ENV
APP_SECRET_KEY=$(openssl rand -base64 32)
SCHOOL_NODE_TOKEN=$(openssl rand -hex 32)
SCHOOL_NODE_WORKER=true
PASSWORD_STORAGE_ENABLED=false
SCHEDULER_ENABLED=false
DB_PATH=$dir/data/node.db
ENV
  )
fi
chown root:kebiao-node "$dir/.env"
chmod 640 "$dir/.env"
[[ -x "$dir/.venv/bin/python" ]] || python3 -m venv "$dir/.venv"
"$dir/.venv/bin/pip" install --disable-pip-version-check -q --require-hashes --no-deps -r deploy/requirements-frozen.txt
"$dir/.venv/bin/pip" check
install -m 644 semesters.json "$dir/"
rsync -a --chown=root:root --chmod=D755,F644 --include='*/' --include='*.py' --exclude='*' app/ "$dir/app/"
install -m 644 deploy/kebiao-node.service /etc/systemd/system/kebiao-node.service
(cd "$dir" && runuser -u kebiao-node -- .venv/bin/python -B -c 'import app.node_server')
systemctl daemon-reload
systemctl enable -q kebiao-node.service
systemctl restart kebiao-node.service
for _ in {1..20}; do
  if [[ "$(curl --max-time 1 -so /dev/null -w '%{http_code}' -X POST http://127.0.0.1:18971/v1/ping || true)" == 403 ]]; then
    systemctl is-active kebiao-node.service
    exit 0
  fi
  sleep 1
done
echo "节点启动失败，请检查 journalctl -u kebiao-node" >&2
exit 1
