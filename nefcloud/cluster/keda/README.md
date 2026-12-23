# KEDA

**Why:** a plain HorizontalPodAutoscaler only knows CPU and memory. Some work, like pr-reviewer's, mostly waits on a model, so its queue is the only useful signal. [KEDA](https://keda.sh/docs/) reads that number and runs an HPA from it.

**How:** the Helm chart, with `values.yaml`. KEDA acts on ScaledObjects only in the namespaces in `watchNamespace`, can scale only Deployments and StatefulSets, and has no RBAC right to read an app's Secrets.

**What its operator may do (RBAC, the cluster's permission rules):**

- In the watched namespaces and in `keda`: scale Deployments and StatefulSets, manage HorizontalPodAutoscalers, create and delete Jobs (for `ScaledJob`, which `flux-app` does not let apps create), and read pods, Services and ConfigMaps. A Job can mount the namespace's Secrets, so a compromised operator can get at them that way.
- Cluster-wide: update any `APIService` and `ValidatingWebhookConfiguration` (the chart grants this so that KEDA can put its own certificate in them).

**Use it from an app:**

1. Add the namespace to `watchNamespace` (a comma-separated list) in `values.yaml`. After that change is on `main`, the Flux Helm workflow opens a PR (branch `flux-helm-sync`) that updates `helmrelease.yaml`. KEDA watches the namespace only after that PR is merged.
2. Add a `ScaledObject` to the app's `deploy/`, and leave `replicas` out of the Deployment. For an event-bus subscription:

```yaml
apiVersion: keda.sh/v1alpha1
kind: ScaledObject
metadata:
  name: receiver
spec:
  scaleTargetRef: {name: receiver}
  minReplicaCount: 1
  maxReplicaCount: 4
  triggers:
    - type: metrics-api
      metadata:
        url: http://gateway.event-bus.svc/v1/topics/<topic>/subscriptions/<subscription>/backlog
        valueLocation: waiting
        targetValue: "1"
```

The app's quota must have room for `maxReplicaCount`.

**Check it:** `kubectl get scaledobject,hpa -n <app>`; `kubectl logs -n keda deploy/keda-operator`.
