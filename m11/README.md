# M11 · Storage: volumes, claims, StorageClasses and StatefulSets

Outline topics 3.6 to 3.8. You follow a PersistentVolumeClaim from Pending to Bound, find out why "local" storage pins a Pod to one node, keep data when a claim is deleted, and run PostgreSQL as a StatefulSet with stable names and disks. Everything runs on kind with local storage; network storage on OCI (Block Volume and File Storage CSI) is covered on the slides.

**Time:** about 1 hour 15 minutes.

**You need:** the kind cluster. No catch-up script: this module creates everything it uses.

> **DRAFT, not yet tested on a lab VM.** Blocks marked **Expected (draft)** describe what should happen; the test run replaces them with real output.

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

**Expected (draft):** one class `standard (default)` with provisioner `rancher.io/local-path`, `ReclaimPolicy Delete`, `VolumeBindingMode WaitForFirstConsumer`, `AllowVolumeExpansion` unset. The provisioner runs as a Deployment and creates each volume as a directory on the node.

## Exercise 2: A claim from Pending to Bound (3.6)

**2.1 WaitForFirstConsumer.**

```bash
kubectl create -f <(yq 'select(.kind=="PersistentVolumeClaim")' 01-pvc-pod.yaml)
kubectl get pvc data
kubectl describe pvc data | tail -3
```

**Expected (draft):** `STATUS Pending`, event `WaitForFirstConsumer: waiting for first consumer to be created before binding`. Nothing is created until a Pod needs it, so the volume can be made on the node the scheduler picks.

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

**Expected (draft):** PVC `Bound` to a PV named `pvc-<uid>`. The PV is a host directory under `/var/local-path-provisioner/…` on the same node as `writer`, and carries a **node affinity** for that node. The file is visible from the node itself: no magic, just a directory.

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

**Expected (draft):** with its node cordoned, the new `writer` stays `Pending`: `… 1 node(s) had volume node affinity conflict` (or `were unschedulable`). After `uncordon` it starts on the same node, and `log.txt` has **two** lines: the data outlived the first Pod.

**Why it matters:** node-local storage is fast and simple, but a Pod using it can never move to another node, and if the node dies the data is gone. Network storage (on OKE: OCI Block Volume through the `oci-bv` StorageClass, or File Storage for `ReadWriteMany`) detaches from one node and attaches to another, so Pods can move. Choose per workload.

## Exercise 3: What happens on delete (3.6)

```bash
kubectl patch pv $PV -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
kubectl delete pod writer; kubectl delete pvc data
kubectl get pv $PV
podman exec $NODE ls $DIR
```

**Expected (draft):** the PV stays, `STATUS Released`, and the directory with `log.txt` is still on the node. With the class default (`Delete`) the PV and directory would be gone.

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

**Expected (draft):** `pg-0` is created first and must be **Ready** before `pg-1` starts (`podManagementPolicy: OrderedReady`, the default). Two claims, `data-pg-0` and `data-pg-1`, one per replica, made from the `volumeClaimTemplates`.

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

**Expected (draft):** each Pod has its own DNS name through the headless Service. The table exists on `pg-0` only (`count` is `0` on `pg-1`): these are two separate databases. A StatefulSet gives identity and storage; **replication is the application's job** (or an operator's: CloudNativePG, MySQL Operator, Oracle's operators).

**4.3 Same name, same disk, after a crash.**

```bash
kubectl get pod pg-0 -o jsonpath='{.metadata.uid}{"\n"}'
kubectl delete pod pg-0
kubectl wait --for=condition=Ready pod/pg-0 --timeout=120s
kubectl get pod pg-0 -o jsonpath='{.metadata.uid}{"\n"}'
kubectl exec pg-0 -- psql -U postgres -tc "SELECT t FROM notes;"
```

**Expected (draft):** a new UID (it's a new Pod) with the **same name** and the same claim `data-pg-0`, so `kept on pg-0` is still there.

**4.4 Scale down and up.**

```bash
kubectl scale sts pg --replicas=1
kubectl get pods -l app=pg; kubectl get pvc
kubectl scale sts pg --replicas=2 && kubectl rollout status sts/pg
```

**Expected (draft):** `pg-1` (the highest ordinal) goes first; `data-pg-1` stays (`whenScaled: Retain`) and is reattached when `pg-1` comes back.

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

The Pod never starts. Find out why using `kubectl describe` on the Pod and the claim, and make it run **without** creating a new StorageClass.

<details><summary>Hint, then the fix</summary>

The Pod is `Pending` with `pod has unbound immediate PersistentVolumeClaims`; the claim is `Pending` with `storageclass.storage.k8s.io "fast-ssd" not found`. A claim's `storageClassName` is immutable, so delete and recreate it with the class that exists (or with no `storageClassName`, which picks the default):

```bash
kubectl delete -f 03-broken-pvc.yaml
yq '(select(.kind=="PersistentVolumeClaim").spec.storageClassName) = "standard"' 03-broken-pvc.yaml | kubectl apply -f -
kubectl wait --for=condition=Ready pod/fastapp
```

</details>

## Clean-up

```bash
kubectl delete pod fastapp --ignore-not-found; kubectl delete pvc fastdata --ignore-not-found
kubectl delete -f 02-postgres.yaml
kubectl delete pvc data-pg-0 data-pg-1 --ignore-not-found
kubectl delete secret pg
kubectl get pvc,pv
```

**Expected (draft):** no claims and no volumes left. StatefulSet claims are **not** deleted with the StatefulSet (`whenDeleted: Retain`): you delete them yourself, on purpose.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| PVC `Pending` forever with a Pod waiting | wrong `storageClassName`, or no default class | `kubectl describe pvc`; `kubectl get sc` |
| Pod `Pending`: `volume node affinity conflict` | local volume's node is cordoned, NotReady or gone | uncordon it; with a dead node the data is lost (local storage) |
| `pg-1` never starts | `pg-0` not Ready (OrderedReady) | `kubectl logs pg-0`; check the Secret `pg` |
| `psql: could not translate host name "pg-0.pg"` | headless Service missing or wrong `serviceName` | `kubectl get svc pg` |
