# Cheat sheet · Kubernetes Platform Engineering

Keep this open all week. PDF version: [CHEATSHEET.pdf](CHEATSHEET.pdf). On your VM it is in `~/lab/course/`.

## 1. Connect (keep the SSH window open all day)

```bash
# macOS / Linux: once
chmod 600 ~/.ssh/k8s-pe-student
# Windows PowerShell: once
icacls $env:USERPROFILE\.ssh\k8s-pe-student /inheritance:r /grant:r "$($env:USERNAME):R"

# Every morning: SSH in and open the Remote Desktop tunnel at the same time
ssh -i ~/.ssh/k8s-pe-student -o ServerAliveInterval=30 -L 13389:127.0.0.1:3389 student@<VM_PUBLIC_IP>
```

- **Desktop:** Remote Desktop client to **`localhost:13389`**, user **`student`**, the class password. Windows: `mstsc`. macOS: Windows App. Linux: Remmina.
- **A web app in your laptop's browser:** add `-L 30080:localhost:30080` (or the port the guide uses) to the SSH command.
- Your seat number, VM address and OCI user are in the details your instructor sent you.

## 2. The `lab` command

| Command | When |
|---|---|
| `lab help` | List the commands |
| `lab status` | Check your cluster, kubectl context and course version |
| `lab cluster` | Your kind cluster is broken or gone (after a VM restart). Takes 3 to 5 minutes |
| `lab start mN` | You are behind: brings you to the start of module N (only if you need it) |
| `lab images mN` | A guide tells you to load a module's images into kind |
| `lab update` | Only when the instructor announces a fix in the course files |

## 3. Clusters, contexts and names

| What | Name |
|---|---|
| Your own kind cluster (1 control plane + 3 workers) | context `kind-lab` |
| The shared OKE cluster (from Module 2) | context `oke`, your namespace `studentNN` |
| Your image in OCIR | `hyd.ocir.io/<tenancy-namespace>/studentNN/web` |
| Your seat number in the shell | `$NN` (set once in Module 1) |

- The prompt shows `(context:namespace)`. **Look at it before every `kubectl` command.**
- Switch: `kubectl config use-context kind-lab`, or add `--context oke` to one command.
- On OKE you can only change things in your own namespace. Anything cluster-wide happens on kind.

## 4. Rules that save time

- **Podman, never Docker.** Podman runs rootless as `student`.
- **Host ports 30000 and up.** Rootless Podman can't use ports below 1024. kind maps `30080`, `30443`, `30090` and `30091` from the VM into the cluster.
- **Always give full image names**, such as `docker.io/library/redis:7`. A short name makes Podman ask a question.
- **Plain Podman ports:** `podman run -p 127.0.0.1:PORT:PORT ...`, because `localhost` on the VM tries IPv6 first.
- **Edit copies, not the course folder.** `~/lab/course` is read-only. Copy a module folder to `~/lab/work/` first.
- **Read guides formatted:** in VS Code on the VM, open the guide and press `Ctrl+Shift+V`.

## 5. When something goes wrong

| Symptom | Fix |
|---|---|
| `UNPROTECTED PRIVATE KEY FILE` | Run the `chmod` or `icacls` line in section 1 again |
| `bind: Address already in use` on 13389 | Another SSH window is still open. Close it, or use `-L 23389:127.0.0.1:3389` and connect to `localhost:23389` |
| Remote Desktop is black or slow | Reconnect. Set 1920 x 1080 and 16-bit colour in the client. Turn your Zoom video off during labs |
| `The connection to the server ... was refused` | Your kind cluster is gone: `lab cluster` |
| `kubectl` acts on the wrong cluster | Check the prompt, then `kubectl config use-context kind-lab` |
| You skipped or broke an earlier module | `lab start mN` for the module you are starting |
| You want to redo an earlier module | Finish your current module's clean-up (or `lab cluster` for a fresh cluster), then `lab start mN`. It only adds what module N needs and never removes what a later module installed |
| Can't copy text from the desktop to your laptop | In the desktop's terminal use right-click → Copy (Ctrl+Shift+C doesn't reach Windows over RDP). Easier: run commands in your SSH window |
| Chrome asks for a keyring password | Click **Cancel** |
| `ImagePullBackOff` on OKE | Check the image path, the tag and the `ocir-pull` Secret (Module 2, exercise 9) |

## 6. Getting help on Zoom

- **Checkpoints:** react with a green **yes** when you see the guide's Expected output, and a red **no** if you are stuck.
- **In chat:** start with your seat number, then paste the command and the error as text: `seat 07: kubectl apply ... -> error: ...`. No phone photos.
- **Stuck for more than 5 minutes:** ask for a help room. You'll share your screen there while the class carries on.

## 7. Where things are

- **Guides:** `~/lab/course/mN/README.md`, or this repository on GitHub.
- **Slides (PDF):** `~/lab/course/slides/`, or the links in the [README](README.md).
- **Day 1 start:** [START-HERE.md](START-HERE.md).
- **Terms:** [GLOSSARY.md](GLOSSARY.md), module by module with an A-Z index.
- **Optional viewer:** Headlamp (desktop: Applications → Development → Headlamp) shows `kind-lab` and `oke`. On `oke`, add your namespace once: gear icon → Cluster → `oke` → Allowed namespaces → `student$NN` → **+**. The exercises use `kubectl`.
- **Your work:** `~/lab/work/`. Push anything you want to keep to your own GitHub before the course ends: the lab VMs are deleted afterwards.
