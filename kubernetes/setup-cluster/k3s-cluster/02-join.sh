#!/usr/bin/env bash
#
# Prepare this PC to join an existing k3s cluster as an agent (worker) node.
#
#   ./02-join.sh <server-ip> <token> [node-ip]
#   GPU=0 ./02-join.sh ...      join as CPU-only even if this PC has a GPU
#
# <token>   on the server: sudo cat <k3s-cluster>/_k3s/data/server/node-token
# [node-ip] optional, the IP this PC should use when it has several NICs
#
set -euo pipefail

if [ $# -lt 2 ]; then
    echo "usage: $0 <server-ip> <token> [node-ip]"
    exit 1
fi

server_ip=$1
token=$2
node_ip=${3:-}
lokasi=$(pwd)/_k3s-agent

mkdir -p "$lokasi"
cd "$lokasi"

echo "operating on $lokasi ..."
echo "after this, cd to $lokasi "

# GPU node? label it so the NVIDIA device plugin runs here
# GPU=auto (default) detects the GPU; GPU=0 ./02-join.sh ... joins as CPU-only
GPU="${GPU:-auto}"
gpu_label=""
if [ "$GPU" != 0 ] && command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
    echo "NVIDIA GPU found: will label this node nvidia.com/gpu.present=true"
    gpu_label="  - nvidia.com/gpu.present=true"
else
    echo "No NVIDIA GPU found: joining as a CPU-only node"
fi

cat <<EOF > "$PWD/config.yaml"
server: "https://$server_ip:6443"
token: "$token"
data-dir: "$PWD/data"
EOF
if [ -n "$node_ip" ]; then
    iface="$(ip -o -4 addr show | awk -v ip="$node_ip" 'index($4, ip"/") == 1 {print $2; exit}')"
    if [ -z "$iface" ]; then
        echo "ERROR: no network interface on this PC has the address $node_ip"
        exit 1
    fi
    printf 'node-ip: "%s"\nflannel-iface: "%s"\n' "$node_ip" "$iface" >> "$PWD/config.yaml"
fi
if [ -n "$gpu_label" ]; then
    printf 'node-label:\n%s\n' "$gpu_label" >> "$PWD/config.yaml"
fi
chmod 600 config.yaml      # contains the cluster token

mkdir -p data logs

cat <<'EOF' > start.sh
#!/usr/bin/env bash

set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

K3S_TMUX=(sudo tmux -S "$DIR/tmux-agent")
K3S_LOG="$DIR/logs/k3s-agent.log"

die() { echo; echo "ERROR: $*" >&2; exit 1; }

# --- prerequisites -----------------------------------------------------------
command -v k3s  >/dev/null 2>&1 || die "k3s binary not found in PATH (use the same version as the server)."
command -v tmux >/dev/null 2>&1 || die "tmux is not installed."
k3s --version | head -n 1

sudo -v
SERVER="$(sudo awk -F'"' '/^server:/ {print $2}' "$DIR/config.yaml")"

GPU=0
if sudo grep -q 'nvidia.com/gpu.present=true' "$DIR/config.yaml"; then
    GPU=1
    echo "Checking NVIDIA prerequisites..."
    nvidia-smi -L || die "nvidia-smi failed; check the driver."
    command -v nvidia-container-runtime >/dev/null 2>&1 ||
        die "NVIDIA Container Toolkit is not installed."
fi

echo -n "Checking server $SERVER ... "
[ "$(curl -sk --max-time 5 "$SERVER/ping")" = "pong" ] ||
    die "cannot reach $SERVER (check the IP and that TCP 6443 is open)."
echo "ok"

mkdir -p "$DIR/data" "$DIR/logs"

# --- start k3s agent ---------------------------------------------------------
if "${K3S_TMUX[@]}" has-session 2>/dev/null; then
    echo "k3s agent is already running in $DIR/tmux-agent."
else
    "${K3S_TMUX[@]}" new-session -d \
        "env 'PATH=$PATH' k3s agent --config '$DIR/config.yaml' 2>&1 | tee -a '$K3S_LOG'"
    echo "Started k3s agent."
fi
echo "Logs: $K3S_LOG  (live: sudo tmux -S $DIR/tmux-agent attach)"

# --- wait until the kubelet is healthy (it only gets there after joining) ----
echo -n "Waiting for the agent to join"
end=$((SECONDS + 180))
until [ "$(curl -s --max-time 2 http://127.0.0.1:10248/healthz)" = "ok" ]; do
    "${K3S_TMUX[@]}" has-session 2>/dev/null ||
        die "k3s agent has exited. Last log lines:
$(tail -n 20 "$K3S_LOG" 2>/dev/null)"
    (( SECONDS < end )) || die "timed out; see $K3S_LOG"
    echo -n "."
    sleep 2
done
echo " ok"

if [ "$GPU" = 1 ]; then
    sudo grep -q nvidia-container-runtime "$DIR/data/agent/etc/containerd/config.toml" ||
        die "k3s did not detect the NVIDIA runtime."
    echo "NVIDIA runtime detected."
fi

echo "Joined. On the server, check with: kubectl get nodes -o wide"
EOF

cat <<'EOF' > stop.sh
#!/usr/bin/env bash
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sudo tmux -S "$DIR/tmux-agent" send-keys C-c
sleep 5
sudo tmux -S "$DIR/tmux-agent" kill-server 2>/dev/null
EOF

chmod +x start.sh stop.sh

