N=${1:-4}

kubectl delete pod -l app=gpu-test --ignore-not-found

for i in $(seq 1 "$N"); do
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: gpu-test-$i
  labels:
    app: gpu-test
spec:
  restartPolicy: Never
  runtimeClassName: nvidia
  containers:
    - name: gpu-test
      image: nvidia/cuda:12.9.0-base-ubuntu22.04
      command: ["/bin/sh", "-c", "while true; do sleep 1000; done"]
      resources:
        limits:
          nvidia.com/gpu: 1
EOF
done

kubectl wait --for=condition=Ready pod -l app=gpu-test --timeout=120s || true
kubectl get pods -l app=gpu-test

for i in $(seq 1 "$N"); do
  echo "gpu-test-$i: $(kubectl exec gpu-test-$i -- nvidia-smi -L 2>/dev/null || echo 'not running')"
done

