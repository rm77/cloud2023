#!/usr/bin/env bash
#
dashboardport=22222
lokasi=$(pwd)/_k3s


mkdir -p $lokasi
cd $lokasi



echo "operating on $lokasi ..."
echo "after this, cd to $lokasi "

echo 'DASHBOARDPORT='$dashboardport >> settings.txt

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

# Check prerequisites
echo "Checking NVIDIA prerequisites..."

nvidia-smi

if ! command -v nvidia-container-runtime >/dev/null 2>&1; then
    echo "ERROR: NVIDIA Container Toolkit is not installed."
    exit 1
fi

echo "NVIDIA runtime: $(command -v nvidia-container-runtime)"

mkdir -p "$DIR/data"
mkdir -p "$DIR/logs"

sudo -v

# Start K3s
# K3s automatically detects NVIDIA container runtime

sudo tmux -S "$DIR/tmux-server" new-session \
    -d  \
    "sudo env 'PATH=$PATH' k3s server \
    --data-dir '$DIR/data' \
    --config '$DIR/config.yaml'"

echo "Started K3s in tmux session ."

echo "View logs:"
echo "sudo tmux -S $DIR/tmux-server attach -t0"

# Wait for Kubernetes API
echo "Waiting for K3s API..."

until kubectl get nodes >/dev/null 2>&1; do
    sleep 2
done

until KUBECONFIG="$(pwd)/kubeconfig.yaml" kubectl get nodes 2>/dev/null | grep -q " Ready "; do
  echo -n "."
  sleep 2
done
export KUBECONFIG=$(pwd)/kubeconfig.yaml
kubectl wait --for=condition=Ready nodes --all --timeout=300s
kubectl get nodes

sudo tmux -S "$DIR/tmux-octant" new-session \
    -d \
    "sudo env 'KUBECONFIG=$KUBECONFIG' 'PATH=$PATH' octant	--disable-open-browser --disable-origin-check  --listener-addr 0.0.0.0:$DASHBOARDPORT --accepted-hosts 0.0.0.0 "

# Verify NVIDIA runtime detection
echo "Checking NVIDIA container runtime..."

if ! sudo grep -q nvidia-container-runtime \
    "$DIR/data/agent/etc/containerd/config.toml"; then

    echo "ERROR: K3s did not detect NVIDIA runtime."
    exit 1
fi

kubectl get runtimeclass

# Label local GPU node
NODE_NAME="$(hostname | tr '[:upper:]' '[:lower:]')"

kubectl label node "$NODE_NAME" \
    nvidia.com/gpu.present=true --overwrite

# Install NVIDIA Device Plugin
helm repo add nvdp \
    https://nvidia.github.io/k8s-device-plugin \
    --force-update

helm repo update

helm upgrade --install nvidia-device-plugin \
    nvdp/nvidia-device-plugin \
    --namespace nvidia-device-plugin \
    --create-namespace \
    --version 0.17.1 \
    --set runtimeClassName=nvidia \
    --set-string 'nodeSelector.nvidia\.com/gpu\.present=true' \
    --wait \
    --timeout 300s

# Display GPU resources
echo "NVIDIA GPU resources:"

kubectl get nodes \
    -o custom-columns='NODE:.metadata.name,GPU:.status.capacity.nvidia\.com/gpu,ALLOCATABLE:.status.allocatable.nvidia\.com/gpu'

kubectl get pods -n nvidia-device-plugin -o wide

echo "K3s startup completed."
echo "Use: export KUBECONFIG=$DIR/kubeconfig.yaml"


EOF




cat <<'EOF' > stop.sh
#!/usr/bin/env bash
#!/usr/bin/env bash
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sudo tmux -S "$DIR/tmux-octant" kill-server 2>/dev/null
sudo tmux -S "$DIR/tmux-server" send-keys C-c
sleep 5
sudo tmux -S "$DIR/tmux-server" kill-server 2>/dev/null
# stop leftover pod processes (what k3s-killall.sh does)
sudo pkill -f "containerd-shim.*$DIR/data" || true
# unmount the pods' volume and network mounts
grep -o "$DIR/data[^ ]*" /proc/self/mounts | sort -r | xargs -r -n1 sudo umount 2>/dev/null
EOF

chmod +x start.sh stop.sh

