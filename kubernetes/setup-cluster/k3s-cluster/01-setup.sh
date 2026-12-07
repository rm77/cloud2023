#!/usr/bin/env bash
#
dashboardport=22222
lokasi=$(pwd)/_k3s


mkdir -p $lokasi
cd $lokasi



echo "operating on $lokasi ..."
echo "after this, cd to $lokasi "

echo 'DASHBOARDPORT='$dashboardport > settings.txt

cat <<EOF > "$PWD/audit-policy.yaml"
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  - level: Metadata
    resources:
    - group: ""
      resources: ["pods", "pods/exec"]
EOF

# 2. Create the self-contained K3s config.yaml
cat <<EOF > "$PWD/config.yaml"
data-dir: "$PWD/data"
write-kubeconfig: "$PWD/kubeconfig.yaml"
write-kubeconfig-mode: "0644"
tls-san:
  - "127.0.0.1"
disable:
  - traefik
  - servicelb
kube-apiserver-arg:
  - "audit-policy-file=$PWD/audit-policy.yaml"
  - "audit-log-path=$PWD/logs/audit.log"
  - "audit-log-maxage=7"
  - "audit-log-maxbackup=3"
EOF

mkdir -p data
mkdir -p logs

# Configure containerd runtime for NVIDIA


cat <<'EOF' > start.sh
#!/usr/bin/env bash

set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

. ./settings.txt

export DASHBOARDPORT
export KUBECONFIG="$DIR/kubeconfig.yaml"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

DEVICE_PLUGIN_VERSION=0.17.1
K3S_TMUX=(sudo tmux -S "$DIR/tmux-server")
K3S_LOG="$DIR/logs/k3s.log"

die() { echo; echo "ERROR: $*" >&2; exit 1; }

# wait_for <seconds> <what> <command...>
# polls the command; gives up on timeout or if k3s has exited
wait_for() {
    local timeout=$1 what=$2
    shift 2
    local end=$((SECONDS + timeout))
    echo -n "Waiting for $what"
    until "$@" >/dev/null 2>&1; do
        "${K3S_TMUX[@]}" has-session 2>/dev/null ||
            die "k3s has exited. Last log lines:
$(tail -n 20 "$K3S_LOG" 2>/dev/null)"
        (( SECONDS < end )) || die "timed out after ${timeout}s waiting for $what"
        echo -n "."
        sleep 2
    done
    echo " ok"
}

node_registered() { [ -n "$(kubectl get nodes -o name 2>/dev/null)" ]; }

# GPU registered on this (server) node?
gpu_allocatable() {
    local n
    n="$(kubectl get nodes -l node-role.kubernetes.io/control-plane \
        -o jsonpath='{.items[*].status.allocatable.nvidia\.com/gpu}')"
    [ -n "$n" ] && [ "$n" != "0" ]
}

# --- prerequisites -----------------------------------------------------------
# GPU=auto (default) detects the GPU; GPU=0 ./start.sh forces CPU-only mode
GPU="${GPU:-auto}"
if [ "$GPU" = auto ]; then
    if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
        GPU=1
    else
        GPU=0
    fi
fi

if [ "$GPU" = 1 ]; then
    echo "Checking NVIDIA prerequisites..."
    nvidia-smi -L || die "nvidia-smi failed; check the driver (or run: GPU=0 $0)."
    command -v nvidia-container-runtime >/dev/null 2>&1 ||
        die "NVIDIA Container Toolkit is not installed (or run: GPU=0 $0)."
    echo "NVIDIA runtime: $(command -v nvidia-container-runtime)"
else
    echo "No NVIDIA GPU: starting k3s in CPU-only mode."
fi

mkdir -p "$DIR/data" "$DIR/logs"
sudo -v

# --- start k3s ---------------------------------------------------------------
# K3s detects nvidia-container-runtime and adds the "nvidia" runtime to containerd.
if "${K3S_TMUX[@]}" has-session 2>/dev/null; then
    echo "k3s is already running in $DIR/tmux-server; not starting a second one."
else
    "${K3S_TMUX[@]}" new-session -d \
        "env 'PATH=$PATH' k3s server --config '$DIR/config.yaml' 2>&1 | tee -a '$K3S_LOG'"
    echo "Started k3s."
fi
echo "Logs: $K3S_LOG  (live: sudo tmux -S $DIR/tmux-server attach)"

wait_for 180 "API server" kubectl get --raw /readyz
wait_for 120 "node registration" node_registered
kubectl wait --for=condition=Ready nodes --all --timeout=300s
kubectl get nodes

# --- dashboard ---------------------------------------------------------------
sudo tmux -S "$DIR/tmux-octant" has-session 2>/dev/null ||
    sudo tmux -S "$DIR/tmux-octant" new-session -d \
        "env 'KUBECONFIG=$KUBECONFIG' 'PATH=$PATH' octant --disable-open-browser --disable-origin-check --listener-addr 0.0.0.0:$DASHBOARDPORT --accepted-hosts 0.0.0.0"

# --- this server's own GPU ---------------------------------------------------
# The device plugin only runs on nodes with this label: the server labels
# itself here, GPU agents get it from 02-join.sh.
if [ "$GPU" = 1 ]; then
    echo "Checking NVIDIA container runtime..."
    sudo grep -q nvidia-container-runtime "$DIR/data/agent/etc/containerd/config.toml" ||
        die "k3s did not detect the NVIDIA runtime."
    kubectl label nodes -l node-role.kubernetes.io/control-plane \
        nvidia.com/gpu.present=true --overwrite
else
    # remove a label left over from an earlier GPU-mode start
    kubectl label nodes -l node-role.kubernetes.io/control-plane \
        nvidia.com/gpu.present- >/dev/null 2>&1 || true
fi

# --- RuntimeClass "nvidia" (used by the device plugin on every GPU node) -----
# K3s normally creates it; create it here if it has not appeared after 30s.
for _ in $(seq 15); do
    kubectl get runtimeclass nvidia >/dev/null 2>&1 && break
    sleep 2
done
if ! kubectl get runtimeclass nvidia >/dev/null 2>&1; then
    echo "Creating RuntimeClass nvidia..."
    kubectl apply -f - <<'RC'
apiVersion: node.k8s.io/v1
kind: RuntimeClass
metadata:
  name: nvidia
handler: nvidia
RC
fi
kubectl get runtimeclass

# --- NVIDIA device plugin ----------------------------------------------------
# Installed in both modes: with no GPU node it simply runs nowhere, and it
# starts on a GPU agent as soon as one joins.
# only go to the network when the plugin is missing or at another version
if helm list -n nvidia-device-plugin -f '^nvidia-device-plugin$' -o json 2>/dev/null |
        grep -q "\"nvidia-device-plugin-$DEVICE_PLUGIN_VERSION\""; then
    echo "NVIDIA device plugin $DEVICE_PLUGIN_VERSION already installed."
else
    helm repo add nvdp https://nvidia.github.io/k8s-device-plugin --force-update
    helm repo update nvdp
    helm upgrade --install nvidia-device-plugin nvdp/nvidia-device-plugin \
        --namespace nvidia-device-plugin \
        --create-namespace \
        --version "$DEVICE_PLUGIN_VERSION" \
        --set runtimeClassName=nvidia \
        --set-string 'nodeSelector.nvidia\.com/gpu\.present=true' \
        --wait \
        --timeout 300s
fi

if [ "$GPU" = 1 ]; then
    wait_for 120 "nvidia.com/gpu to appear on this node" gpu_allocatable
fi

echo "NVIDIA GPU resources (all nodes):"
kubectl get nodes \
    -o custom-columns='NODE:.metadata.name,GPU:.status.capacity.nvidia\.com/gpu,ALLOCATABLE:.status.allocatable.nvidia\.com/gpu'
kubectl get pods -n nvidia-device-plugin -o wide

if [ "$GPU" = 1 ]; then
    echo "K3s startup completed (server with GPU)."
else
    echo "K3s startup completed (server CPU-only; GPU agents can still join)."
fi
echo "Use: export KUBECONFIG=$DIR/kubeconfig.yaml"
EOF




cat <<'EOF' > stop.sh
#!/usr/bin/env bash
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sudo tmux -S "$DIR/tmux-octant" kill-server 2>/dev/null
sudo tmux -S "$DIR/tmux-server" send-keys C-c
sleep 5
sudo tmux -S "$DIR/tmux-server" kill-server 2>/dev/null

EOF

chmod +x start.sh stop.sh

