# M11 · Storage: volumes, claims, StorageClasses and StatefulSets

Outline topics 3.6 to 3.8. You follow a PersistentVolumeClaim from Pending to Bound, find out why "local" storage pins a Pod to one node, keep data when a claim is deleted, and run PostgreSQL as a StatefulSet with stable names and disks. Everything runs on kind with local storage; network storage on OCI (Block Volume and File Storage CSI) is covered on the slides.

**Time:** about 1 hour 15 minutes.

Key terms: [GLOSSARY.md#m11](../GLOSSARY.md#m11)

**You need:** the kind cluster. No catch-up script: this module creates everything it uses.

## Before you start

```bash
lab status
cp -r ~/lab/course/m11 ~/lab/work/ && cd ~/lab/work/m11
```

**Three objects, three roles.** A **PersistentVolume (PV)** is a piece of storage (a disk, a directory, an NFS share). A **PersistentVolumeClaim (PVC)** is a request for storage by an app ("1 GiB, ReadWriteOnce"). A **StorageClass** tells Kubernetes *how* to create PVs on demand (which provisioner, which parameters, when to bind, what to do on delete). Apps only ever see the claim.

## Exercise 1: What storage this cluster offers (3.6)

```bash
kubectl get storageclass
kubectl describe storageclass standard
kubectl -n local-path-storage get deploy,cm
```

**Expected:**

```
NAME                 PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
standard (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   false                  7h26m
...
deployment.apps/local-path-provisioner   1/1     1            1           7h26m
configmap/local-path-config   4      7h26m
```

One class, `standard`, marked default: a claim without `storageClassName` gets it. The provisioner (`rancher.io/local-path`) runs as a Deployment and creates each volume as a directory on a node; its ConfigMap says where. `Delete` means the volume goes when its claim goes; `WaitForFirstConsumer` is explained next.

## Exercise 2: A claim from Pending to Bound (3.6)

**2.1 WaitForFirstConsumer.**

```bash
yq 'select(.kind=="PersistentVolumeClaim")' 01-pvc-pod.yaml | kubectl apply -f -
kubectl get pvc data
kubectl describe pvc data | tail -3
```

**Expected:**

```
NAME   STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
data   Pending                                      standard       <unset>                 0s
  Normal  WaitForFirstConsumer  0s    persistentvolume-controller  waiting for first consumer to be created before binding
```

Nothing is created until a Pod needs the claim, so the volume can be made on the node the scheduler picks for that Pod. With `Immediate` binding, the volume would be created first, possibly on a node the Pod can't use.

**2.2 Add the Pod.**

```bash
kubectl apply -f 01-pvc-pod.yaml
kubectl wait --for=condition=Ready pod/writer
kubectl get pvc data; kubectl get pv
PV=$(kubectl get pvc data -o jsonpath='{.spec.volumeName}')
kubectl get pv $PV -o jsonpath='{.spec.hostPath.path}{"\n"}{.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}{"\n"}'
NODE=$(kubectl get pod writer -o jsonpath='{.spec.nodeName}'); echo "writer runs on $NODE"
DIR=$(kubectl get pv $PV -o jsonpath='{.spec.hostPath.path}'); echo $DIR
podman exec $NODE cat $DIR/log.txt
```

**Expected** (the Pod is Ready in about 8 seconds):

```
NAME   STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   ...
data   Bound    pvc-ed9ad37e-66ed-4f96-afce-dea1fc3fc235   1Gi        RWO            standard       ...
NAME                                       CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS   CLAIM          ...
pvc-ed9ad37e-66ed-4f96-afce-dea1fc3fc235   1Gi        RWO            Delete           Bound    default/data   ...
/var/local-path-provisioner/pvc-ed9ad37e-66ed-4f96-afce-dea1fc3fc235_default_data
lab-worker
writer runs on lab-worker
/var/local-path-provisioner/pvc-ed9ad37e-66ed-4f96-afce-dea1fc3fc235_default_data
23:22:23 written by writer on lab-worker
```

The claim is `Bound` to a PV named `pvc-<claim uid>`, created on demand. The PV is a directory on the node that runs `writer`, and it carries a **node affinity** for that node. The file is visible from the node itself: no magic, just a directory.

**2.3 Data survives the Pod, and pins it.**

```bash
kubectl delete pod writer
kubectl cordon $NODE
kubectl apply -f 01-pvc-pod.yaml
sleep 10; kubectl get pod writer
kubectl describe pod writer | grep -A3 Events | tail -2
kubectl uncordon $NODE
kubectl wait --for=condition=Ready pod/writer
kubectl exec writer -- cat /data/log.txt
```

**Expected:**

```
writer   0/1     Pending   0          10s
  Warning  FailedScheduling  10s   default-scheduler  0/4 nodes are available: 1 node(s) had untolerated taint(s), 1 node(s) were unschedulable, 2 node(s) didn't match PersistentVolume's node affinity. ...
node/lab-worker uncordoned
pod/writer condition met
23:22:23 written by writer on lab-worker
23:23:14 written by writer on lab-worker
```

Read the scheduler's message node by node: the control plane has a taint, `lab-worker` is cordoned, and the other two workers don't match the **volume's** node affinity. The new Pod may only run where its data is. After `uncordon` it starts within 2 seconds on the same node, and `log.txt` has **two** lines: the data outlived the first Pod.

**Why it matters:** node-local storage is fast and simple, but a Pod using it can never move to another node, and if the node dies the data is gone. Network storage (on OKE: OCI Block Volume through the `oci-bv` StorageClass, or File Storage for `ReadWriteMany`) detaches from one node and attaches to another, so Pods can move. Choose per workload.

## Exercise 3: What happens on delete (3.6)

```bash
kubectl patch pv $PV -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
kubectl delete pod writer; kubectl delete pvc data
kubectl get pv $PV
podman exec $NODE ls $DIR
```

**Expected:**

```
NAME                                       CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS     CLAIM          ...
pvc-ed9ad37e-66ed-4f96-afce-dea1fc3fc235   1Gi        RWO            Retain           Released   default/data   ...
log.txt
```

The PV stays, `Released`, and the directory with `log.txt` is still on the node. With the class default (`Delete`), the PV and the directory would be gone seconds after the claim.

A Released PV is **not** reused automatically: its `claimRef` still names the deleted claim, so that someone else's new claim can't get your data by accident. To reuse it on purpose, an admin clears the `claimRef`; to throw it away, deletes the PV (and, for `Retain`, the underlying storage by hand).

```bash
kubectl delete pv $PV
podman exec $NODE rm -rf $DIR          # Retain: the storage itself is yours to remove
```

## Exercise 4: StatefulSets (3.7)

**4.1 Create it.**

```bash
kubectl create secret generic pg --from-literal=password="$(openssl rand -hex 12)"
cat 02-postgres.yaml
kubectl apply -f 02-postgres.yaml
kubectl get pods -l app=pg -w            # Ctrl+C when pg-1 is Running
kubectl get pvc
```

**Expected** (both Ready in about 15 seconds): `pg-0` starts first and must be **Ready** before `pg-1` is even created (`podManagementPolicy: OrderedReady`, the default). Measured: `pg-0` started 23:23:57 and was Ready at 23:24:01; `pg-1` started at 23:24:05. Two claims, one per replica, made from the `volumeClaimTemplates`:

```
data-pg-0   Bound    pvc-5050f010-…   1Gi   RWO   standard   14s
data-pg-1   Bound    pvc-f994a16a-…   1Gi   RWO   standard   7s
```

**4.2 Stable names.**

```bash
kubectl run psql --rm -it --image=docker.io/library/postgres:16 --restart=Never \
  --env=PGPASSWORD="$(kubectl get secret pg -o jsonpath='{.data.password}' | base64 -d)" -- sh
# inside:
getent hosts pg-0.pg pg-1.pg
psql -h pg-0.pg -U postgres -c "CREATE TABLE notes(t text); INSERT INTO notes VALUES ('kept on pg-0');"
psql -h pg-1.pg -U postgres -c "SELECT count(*) FROM pg_tables WHERE tablename='notes';"
exit
```

**Expected:**

```
10.244.4.82     pg-0.pg.default.svc.cluster.local
10.244.2.85     pg-1.pg.default.svc.cluster.local
CREATE TABLE
INSERT 0 1
 count
-------
     0
```

Each Pod has its own DNS name through the headless Service `pg`. The table exists on `pg-0` only (`count` is `0` on `pg-1`): these are two separate databases. A StatefulSet gives identity and storage; **replication is the application's job** (or an operator's: CloudNativePG, MySQL Operator, Oracle's operators).

**4.3 Same name, same disk, after a crash.**

```bash
kubectl get pod pg-0 -o jsonpath='{.metadata.uid}{"\n"}'
kubectl delete pod pg-0
kubectl wait --for=condition=Ready pod/pg-0 --timeout=120s
kubectl get pod pg-0 -o jsonpath='{.metadata.uid}{"\n"}'
kubectl exec pg-0 -- psql -U postgres -tc "SELECT t FROM notes;"
```

**Expected:** two different UIDs (`8e6458b0-…`, then `be369755-…`): it's a new Pod, with the **same name** and the same claim `data-pg-0`, so ` kept on pg-0` is still there. It was Ready again about 1 second after `kubectl delete` returned.

**4.4 Scale down and up.**

```bash
kubectl scale sts pg --replicas=1
kubectl wait --for=delete pod/pg-1 --timeout=60s     # a few seconds: PostgreSQL shuts down cleanly
kubectl get pods -l app=pg; kubectl get pvc
kubectl scale sts pg --replicas=2 && kubectl rollout status sts/pg
kubectl get pod pg-1 -o jsonpath='{.spec.volumes[0].persistentVolumeClaim.claimName}{"\n"}'
```

**Expected:** only `pg-0` left (the highest ordinal goes first), but both claims still `Bound`: `data-pg-1` stays (`whenScaled: Retain`) and is reattached when `pg-1` comes back.

**Why it matters:** Deployments treat Pods as interchangeable; StatefulSets give each one an ordinal, a stable network name and its own disk, and change them in order. That's what clustered software (databases, Kafka, ZooKeeper, etcd) needs to find its peers and its data.

## Exercise 5: Local vs network storage (3.8, discussion)

| | Local (kind's `standard`, node disks) | OCI Block Volume (`oci-bv` on OKE) | OCI File Storage (FSS CSI) |
|---|---|---|---|
| Access mode | ReadWriteOnce | ReadWriteOnce | ReadWriteMany |
| Pod can move to another node | no (node affinity) | yes: detach, then attach | yes: mounted everywhere |
| Survives node loss | no | yes | yes |
| Grow online | no | yes (never shrink) | n/a (file system grows) |
| Typical use | caches, scratch, lab clusters | databases, StatefulSets | shared content, legacy apps |

The objects you used (PVC, StorageClass, `volumeClaimTemplates`) are the same on OKE; only the StorageClass changes.

## Break-fix challenge

```bash
kubectl apply -f 03-broken-pvc.yaml
sleep 20; kubectl get pod fastapp; kubectl get pvc fastdata
```

The Pod never starts (`Pending` after 20 seconds, and so is the claim). Find out why using `kubectl describe` on the Pod and the claim, and make it run **without** creating a new StorageClass.

<details><summary>Hint, then the fix</summary>

The Pod's event: `0/4 nodes are available: pod has unbound immediate PersistentVolumeClaims`. The claim's event: `ProvisioningFailed … storageclass.storage.k8s.io "fast-ssd" not found`. A claim's `storageClassName` is immutable, so delete and recreate it with the class that exists (or with no `storageClassName`, which picks the default):

```bash
kubectl delete -f 03-broken-pvc.yaml
yq '(select(.kind=="PersistentVolumeClaim").spec.storageClassName) = "standard"' 03-broken-pvc.yaml | kubectl apply -f -
kubectl wait --for=condition=Ready pod/fastapp
```

The Pod is Ready about 8 seconds later.

</details>

## Clean-up

```bash
kubectl delete pod fastapp --ignore-not-found; kubectl delete pvc fastdata --ignore-not-found
kubectl delete -f 02-postgres.yaml
kubectl delete pvc data-pg-0 data-pg-1 --ignore-not-found
kubectl delete secret pg
kubectl get pvc,pv
```

**Expected:** for a few seconds the PVs show `Released` while the provisioner removes their directories (class policy `Delete`), then `No resources found`. StatefulSet claims are **not** deleted with the StatefulSet (`whenDeleted: Retain`): you delete them yourself, on purpose.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| PVC `Pending` forever with a Pod waiting | wrong `storageClassName`, or no default class | `kubectl describe pvc`; `kubectl get sc` |
| Pod `Pending`: `volume node affinity conflict` | local volume's node is cordoned, NotReady or gone | uncordon it; with a dead node the data is lost (local storage) |
| `pg-1` never starts | `pg-0` not Ready (OrderedReady) | `kubectl logs pg-0`; check the Secret `pg` |
| `psql: could not translate host name "pg-0.pg"` | headless Service missing or wrong `serviceName` | `kubectl get svc pg` |
