# KEDA

**Why:** a plain HorizontalPodAutoscaler only knows CPU and memory. Some work, like pr-reviewer's, mostly waits on a model, so its queue is the only useful signal. [KEDA](https://keda.sh/docs/) reads that number and runs an HPA from it.

**How:** the Helm chart with `values.yaml`, and our own RBAC in `rbac.yaml`. KEDA watches every namespace.

**What its operator may do (RBAC, the cluster's permission rules), in every namespace:**

- Scale Deployments and StatefulSets, manage HorizontalPodAutoscalers, and read pods, Services, ConfigMaps and Jobs.
- Not read Secrets outside its own namespace, `keda` (where it keeps its certificate), and not create or delete Jobs. So `ScaledJob` doesn't work.
- Update any `APIService` and `ValidatingWebhookConfiguration` (so that KEDA can put its own certificate in them).

An app's `ScaledObject` can only scale that app's own workloads, but it names a URL that KEDA fetches.

**Use it from an app:** add a `ScaledObject` to the app's `deploy/`, and leave `replicas` out of the Deployment. Nothing changes in cluster-infra. For an event-bus subscription:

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

If the app has a ResourceQuota, it must have room for `maxReplicaCount`.

**Check it:** `kubectl get scaledobject,hpa -n <app>`; `kubectl logs -n keda deploy/keda-operator`.

**Upgrade the chart:** change the version in `helm`, then run `helm repo update`, then compare `rbac.yaml` with the RBAC that `helm template keda kedacore/keda --version <new version> -n keda -f values.yaml --set rbac.create=true --set rbac.enabledCustomScaledRefKinds=false` renders. Keep Jobs read-only.
