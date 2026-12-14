# Clinic Demo: first kubeadm control plane

The control plane is clinic-demo-k8s-control-01 in Austria East. Run these
commands as labadmin over SSH. The two workers need the same node preparation,
with cluster initialization performed only on the control plane.

## Inspect and prepare Ubuntu

    hostname
    cat /etc/os-release
    swapon --show
    sudo modprobe overlay
    sudo modprobe br_netfilter
    printf '%s\n' overlay br_netfilter | sudo tee /etc/modules-load.d/kubernetes.conf
    printf '%s\n' \
      'net.ipv4.ip_forward = 1' \
      'net.bridge.bridge-nf-call-iptables = 1' \
      'net.bridge.bridge-nf-call-ip6tables = 1' \
      | sudo tee /etc/sysctl.d/99-kubernetes.conf
    sudo sysctl -p /etc/sysctl.d/99-kubernetes.conf

Swap was already inactive on the control plane.

## Install containerd

    sudo apt-get update
    sudo apt-get install containerd
    containerd --version
    sudo install -d /etc/containerd
    containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
    sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
    grep -n 'SystemdCgroup' /etc/containerd/config.toml
    sudo systemctl restart containerd
    systemctl is-active containerd

Generate the default file only when the VM has no configuration to preserve.
The lab control plane reported containerd 2.2.1.

## Install Kubernetes tools

    sudo install -d -m 755 /etc/apt/keyrings
    curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.36/deb/Release.key \
      | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
    printf '%s\n' 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.36/deb/ /' \
      | sudo tee /etc/apt/sources.list.d/kubernetes.list
    sudo apt-get update
    sudo apt-get install kubelet kubeadm kubectl
    sudo apt-mark hold kubelet kubeadm kubectl
    kubeadm version -o short
    sudo apt-get install cri-tools
    sudo crictl --runtime-endpoint unix:///run/containerd/containerd.sock version

## Initialize the control plane once

Verify the private node address, the intended package version, and that the Pod
CIDR does not overlap the VM or service networks.

    ip -br -4 address
    sudo kubeadm config images pull --kubernetes-version v1.36.8 \
      --cri-socket unix:///run/containerd/containerd.sock
    sudo kubeadm init --kubernetes-version v1.36.8 \
      --apiserver-advertise-address 10.51.2.4 \
      --control-plane-endpoint 10.51.2.4:6443 \
      --pod-network-cidr 172.20.0.0/16 \
      --cri-socket unix:///run/containerd/containerd.sock

    mkdir -p -m 700 "$HOME/.kube"
    sudo install -m 600 -o "$(id -u)" -g "$(id -g)" \
      /etc/kubernetes/admin.conf "$HOME/.kube/config"
    kubectl get nodes -o wide

The control-plane node can show NotReady until Calico is installed. Keep the
admin kubeconfig and the kubeadm join token out of Git and Terraform state.
