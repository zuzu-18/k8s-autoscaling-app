# Autoscaling app on Kubernetes

[![Test](https://github.com/zuzu-18/k8s-autoscaling-app/actions/workflows/test.yml/badge.svg)](https://github.com/zuzu-18/k8s-autoscaling-app/actions/workflows/test.yml)

A small Go service that adds pods when traffic rises and rolls back a bad release without anyone watching. GitHub Actions proves both on a three-node cluster, under load, on every push.

## Result on 23 December 2026

| Check | Result |
|---|---|
| Pods under load | 2 to 8, with 4 ready after 30 seconds |
| Requests while scaling | 3,000 sent, 0 failed |
| Good release | 3,000 sent, 0 failed |
| Bad release | Stopped by itself after 51 seconds; 128 of 2,001 requests failed |

The bad release fails half of its requests on purpose. Only a few pods run it, so most visitors never see it.

## How a release works

1. Argo Rollouts starts the new version on about a quarter of the pods, and always at least one.
2. Prometheus measures the errors from those new pods only, four times.
3. If more than 1% of requests fail in two readings, the old version takes over again.
4. Otherwise the release moves to half the pods, then all of them.

## The bug the test caught

In the first run, the bad release went live. The load test kept its connections open to the old pods, so the new ones got no traffic. Their error rate was "no data", and the check read that as healthy.

Now a reading only counts if there was traffic. Two empty readings pause the release until a person decides, and the test fails unless at least three readings were judged.

## What's in the chart

- **Rollout** with health checks, no root user and a read-only file system
- **Autoscaler** from 2 to 8 pods, aiming for 60% CPU
- **Disruption budget**, so node maintenance can't stop every pod
- **Grafana dashboard** with pods, traffic, failures and response time

## Install it

Your cluster needs metrics-server, [Argo Rollouts](https://argo-rollouts.readthedocs.io/en/stable/installation/) and kube-prometheus-stack. The commands and versions used in the test are in [test/setup.sh](test/setup.sh).

Push the image to your own registry, then:

```bash
helm upgrade --install demo chart -n demo --create-namespace \
  --set image.repository=YOUR_REGISTRY/k8s-autoscaling-app --set image.tag=v1
```

If your Helm release for kube-prometheus-stack isn't called `monitoring`, change `monitoring.release` and `canary.prometheus` in [chart/values.yaml](chart/values.yaml).

## Limits

- Tested on `kind`, not on a cloud cluster.
- Traffic is split by the number of pods, so with 2 pods running, a new version gets about a third of it. Exact percentages need an ingress or service mesh that Argo Rollouts can control.
- The autoscaler adds pods, not nodes. Node scaling depends on your cloud.
- The test shortens the wait before scaling down from 5 minutes to 20 seconds.
