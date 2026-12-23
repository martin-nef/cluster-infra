# KEDA

**Why:** a plain HorizontalPodAutoscaler only knows CPU and memory. Some work, like pr-reviewer's, mostly waits on a model, so its queue is the only useful signal. [KEDA](https://keda.sh/docs/) reads that number and runs an HPA from it.

**How:** the Helm chart, with `values.yaml`. KEDA acts only in the namespaces in `watchNamespace`, can scale only Deployments and StatefulSets, and reads no app's Secrets.

**Use it from an app:**

1. Add the namespace to `watchNamespace` (a comma-separated list).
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
