#!/bin/bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
kubernetes_version=1.36.8
repository=https://pkgs.k8s.io/core:/stable:/v1.36/deb

swapoff -a
sed -Ei '/^[[:space:]]*[^#[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+swap([[:space:]]|$)/s/^/# /' /etc/fstab
printf '%s\n' overlay br_netfilter > /etc/modules-load.d/kubernetes.conf
modprobe overlay
modprobe br_netfilter
printf '%s\n' \
  'net.ipv4.ip_forward = 1' \
  'net.bridge.bridge-nf-call-iptables = 1' \
  'net.bridge.bridge-nf-call-ip6tables = 1' > /etc/sysctl.d/99-kubernetes.conf
sysctl -p /etc/sysctl.d/99-kubernetes.conf

apt-get update
apt-get install -y ca-certificates curl gpg containerd
install -d /etc/containerd
if ! test -s /etc/containerd/config.toml; then
  containerd config default > /etc/containerd/config.toml
fi
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
grep -q 'SystemdCgroup = true' /etc/containerd/config.toml
systemctl enable containerd
systemctl restart containerd

install -d -m 755 /etc/apt/keyrings
curl -fsSL "$repository/Release.key" |
  gpg --batch --yes --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
chmod 644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg
printf 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] %s/ /\n' "$repository" > /etc/apt/sources.list.d/kubernetes.list
apt-get update
package_version=$(apt-cache madison kubeadm | awk -v version="$kubernetes_version" '
  index($3, version "-") == 1 && !found { print $3; found = 1 }
')
if test -z "$package_version"; then
  printf 'Kubernetes %s is unavailable in the configured repository\n' "$kubernetes_version" >&2
  exit 1
fi
apt-get install -y "kubeadm=$package_version" "kubelet=$package_version" "kubectl=$package_version" cri-tools
apt-mark hold kubeadm kubelet kubectl
crictl --runtime-endpoint unix:///run/containerd/containerd.sock version
