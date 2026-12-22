#!/usr/bin/env bash
# Builds two versions of the app and installs everything on the current cluster.
set -euo pipefail
cd "$(dirname "$0")/.."

for v in v1 v2; do
  docker build -q --build-arg VERSION=$v -t k8s-autoscaling-app:$v app
  kind load docker-image k8s-autoscaling-app:$v --name demo
done

kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.2/components.yaml > /dev/null
# Test clusters use self-signed node certificates.
kubectl patch deploy metrics-server -n kube-system --type=json \
  -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

kubectl create namespace argo-rollouts
kubectl apply --server-side -n argo-rollouts -f https://github.com/argoproj/argo-rollouts/releases/download/v1.11.0/install.yaml > /dev/null

helm upgrade --install monitoring kube-prometheus-stack --version 96.9.3 \
  --repo https://prometheus-community.github.io/helm-charts \
  -n monitoring --create-namespace -f test/monitoring.yaml --wait --timeout 8m > /dev/null

kubectl rollout status -n kube-system deploy/metrics-server --timeout=180s
kubectl rollout status -n argo-rollouts deploy/argo-rollouts --timeout=180s

helm upgrade --install demo chart -n demo --create-namespace --set autoscaling.scaleDownSeconds=20
kubectl create configmap load -n demo --from-file=test/load.js
