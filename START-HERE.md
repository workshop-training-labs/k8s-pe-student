# Start here · Day 1, first 15 minutes

Welcome to **Kubernetes Platform Engineering** (7-11 December 2026). Do these two things at the start of Day 1, before Module 1. Your instructor gives you a slip with your seat details (lab VM address, seat name, OCI compartment) and the shared SSH key.

## 1. Connect to your lab VM (5 minutes)

Use the address and key from your slip:

```bash
ssh -i <path-to>/k8s-pe-student.key -o ServerAliveInterval=30 -L 13389:127.0.0.1:3389 student@<your-vm-ip>
lab status
```

`lab status` shows your course files and the cluster file. It may say there is no kind cluster yet: you create it in Module 1, Exercise 5. Keep this SSH session open: it also carries the Remote Desktop tunnel. For the VM's desktop, open a Remote Desktop client to **`localhost:13389`**, user **`student`**, with the class password your instructor gives you.

If SSH times out from your network (some company networks block port 22), tell the instructor straight away.

## 2. Activate your Red Hat Developer Sandbox (10 minutes)

On Day 1 we compare Kubernetes distributions, including **Red Hat OpenShift** (Module 4). You'll use the free **Red Hat Developer Sandbox**: a personal OpenShift project in Red Hat's cloud. Activate it now, because activation can take a few minutes and may ask you to verify a phone number or email address.

1. **Create a free Red Hat account**, or sign in with one you already have: <https://developers.redhat.com/register>
2. **Open <https://developers.redhat.com/developer-sandbox>** and choose to start your sandbox. Complete the verification Red Hat asks for.
3. When it's ready, **open the OpenShift web console** from the sandbox page and check that you can see your project.
4. Keep your Red Hat login at hand for Module 4. The sandbox lasts **30 days**, so you can keep practising after the course.

Do this on your own laptop or on the lab VM's desktop (Chrome is installed there). If verification fails (for example, the code doesn't arrive), tell the instructor: we'll sort it out before Module 4.

## Then

Keep the [cheat sheet](CHEATSHEET.md) ([PDF](CHEATSHEET.pdf)) open all week; look up any unfamiliar term in the [glossary](GLOSSARY.md). Optional viewer: **Headlamp** on your desktop (Applications → Development) shows your clusters graphically; the exercises use `kubectl`, and the cheat sheet section 7 says how to see your namespace on OKE. **Freelens** (also under Applications → Development, or the desktop icon) is a richer desktop UI that reads the same kubeconfig; the guides still use `kubectl`. Then open the [course guides](README.md) and start with [Module 1](m1/README.md).
