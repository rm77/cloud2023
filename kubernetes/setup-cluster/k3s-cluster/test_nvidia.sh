kubectl delete pod gpu-test --ignore-not-found

cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: gpu-test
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
kubectl wait --for=condition=Ready pod/gpu-test --timeout=120s
kubectl exec -it gpu-test -- nvidia-smi

