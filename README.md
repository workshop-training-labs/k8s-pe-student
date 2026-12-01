# Kubernetes Platform Engineering - lab material

Cloned to `~/lab/course` on every lab VM. Run `lab-update` each morning to get the latest version.

| Folder | Module | What's in it |
|---|---|---|
| `app/web/` | M2 onwards | The demo web tier (FastAPI + Redis) and its `Containerfile` |
| `m2/` | M2 | Pods, a multi-container Pod, Redis, ConfigMap, Secret example, web Deployment + Services |
| `m2/oke/` | M2 | The web Deployment for the shared OKE cluster (image from OCIR) |

The lab guide and slides are handed out by your instructor; this repository holds only the files you apply.

**Copy before you edit.** `lab-update` keeps this folder in step with the course. Work in `~/lab/work`:
```bash
cp -r ~/lab/course/m2 ~/lab/work/
```
