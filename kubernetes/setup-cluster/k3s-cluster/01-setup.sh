#!/usr/bin/env bash
#

lokasi=$(pwd)/_k3s

mkdir -p $lokasi
cd $lokasi


echo "operating on $lokasi ..."
echo "after this, cd to $lokasi "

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
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$DIR/data/agent/etc/containerd"
sudo -v
#sudo nvidia-ctk runtime configure \
#  --runtime=containerd \
#  --set-as-default \
#  --config="$DIR/data/agent/etc/containerd/config.toml.tmpl"

sudo nvidia-ctk runtime configure --runtime=containerd
sudo tmux -S ./tmux-server new-session -d "sudo env 'PATH=$PATH' k3s server --data-dir '$DIR/data' --config '$DIR/config.yaml'"

echo "Started K3s in tmux session 'k3s-session'. View logs: tmux -S ./tmux-server at -t0"

echo -n "Waiting for K3s API to become Ready"
until KUBECONFIG="$(pwd)/kubeconfig.yaml" kubectl get nodes 2>/dev/null | grep -q " Ready "; do
  echo -n "."
  sleep 2
done
export KUBECONFIG=$(pwd)/kubeconfig.yaml
kubectl get nodes


helm repo add nvidia https://nvidia.com && helm repo update

helm install gpu-operator nvidia/gpu-operator \
  --namespace gpu-operator --create-namespace \
  --set driver.enabled=false \
  --set toolkit.enabled=false \
  --set operator.defaultRuntime=containerd \
  --set-string "daemonsets.annotations.containerd\.io/config\.path=$DIR/data/agent/etc/containerd/config.toml"


kubectl get ns

EOF

cat <<'EOF' > stop.sh
#!/usr/bin/env bash
sudo tmux -S ./tmux-server send-keys C-c
echo "Sent shutdown signal (Ctrl+C) to 'k3s-lab'..."
sudo pkill -f k3s
EOF

chmod +x start.sh stop.sh

