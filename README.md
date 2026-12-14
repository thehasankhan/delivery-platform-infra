# Delivery Platform Infrastructure

Reusable Terraform for the Azure delivery platform. Start with the remote
state account, isolated CI and runtime networks, and an authenticated ACR.
The Clinic demo is an example deployment profile under examples/.

## Review from Azure Cloud Shell

Set ARM_SUBSCRIPTION_ID to the subscription you intend to use. Confirm that
Microsoft.Storage, Microsoft.Network, and Microsoft.ContainerRegistry are
registered. The bootstrap operator needs permission to create resources and
assign Storage Blob Data Contributor on the state container.

Copy the example files to bootstrap.tfvars, foundation.tfvars, and
foundation.tfbackend at the repository root. Choose globally unique storage
account and registry names and keep the storage account name consistent.
Use non-overlapping network CIDRs if you plan to connect the VNets.

Review the state bootstrap plan first.

    cp examples/bootstrap.tfvars.example bootstrap.tfvars
    cp examples/clinic-demo.tfvars.example foundation.tfvars
    cp examples/foundation.tfbackend.example foundation.tfbackend

Edit the copied files before running these commands.

    export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
    terraform -chdir=bootstrap init
    terraform -chdir=bootstrap plan -var-file=../bootstrap.tfvars -out=bootstrap.tfplan

The bootstrap starts with local state in Cloud Shell. Use a persistent Cloud
Shell filesystem so it survives session termination. After reviewing and applying
this plan, preserve the bootstrap state securely and migrate it to a distinct
state blob using the azurerm backend. Use a separate key such as
clinic-demo/bootstrap.tfstate. The storage account uses Entra authentication
for the state data plane and Azure Blob state locking.

After bootstrap and role assignment propagation, review the foundation plan.

    terraform -chdir=foundation init -backend-config=../foundation.tfbackend
    terraform -chdir=foundation plan -var-file=../foundation.tfvars -out=foundation.tfplan

Confirm pricing and the subscription's Standard ACR allowance before applying.
The registry uses authenticated public HTTPS access with its admin account
disabled. The subnets disable implicit outbound access. Add an explicit
outbound and administration path before placing VMs in them. The optional VM definitions are in foundation/compute.tf. The example uses
Austria East for Kubernetes and Malaysia West for Jenkins. The separate
examples/clinic-demo-vms.tfvars.example profile adds the five VMs to a plan.
Use it with the foundation inputs and set admin_ssh_public_key to the operator’s
OpenSSH public key. Review explicit egress and administration access before apply.
Jenkins setup, kubeadm, inter-region connectivity, and ingress are later stages. Argo CD
owns application deployments.

## Kubernetes node preparation

The [control-plane runbook](runbooks/kubernetes-first-control-plane.md) records
the commands used in the lab. For a new VM, both templates can pass the same
[cloud-init script](cloud-init/kubernetes-node.sh) on first boot:

- Terraform uses the optional prepare_kubernetes flag on individual entries
  in the virtual_machines map. It defaults to false. Keep it false when
  importing the running VMs to avoid a VM replacement due to custom data.
- The [Bicep template](bicep/kubernetes-node.bicep) creates one new private
  Kubernetes VM in an existing subnet. Supply the subnet resource ID, VM size,
  location, and the operator's OpenSSH public key. Use either Bicep or Terraform
  to deploy a particular VM so the same resources have one owner.

The script prepares the node and pins Kubernetes 1.36.8. It needs package
repository access. Check cloud-init status on the new VM before initializing
or joining a cluster. Cluster initialization, kubeconfig setup, Calico, and
worker joins follow in the runbook or a later configuration step. Keep all
join credentials and cluster-admin kubeconfigs outside the templates and Git.

### Validate the Bicep template

From the repository root, compile the template without deploying it:

    az bicep build --file bicep/kubernetes-node.bicep --stdout > /tmp/clinic-kubernetes-node.json

Verified with Bicep CLI 0.49.2. The generated ARM template contains a network
interface and a virtual machine. Keep the generated JSON outside Git.

### Replace a worker and rebuild the cluster

The Clinic VM example keeps the name clinic-demo-k8s-worker-02 and selects
Austria East zone 2 through the runtime location and VM zone inputs. This
worker opts in to cloud-init preparation. The example also declares a static
control-plane IP for a fresh deployment. For replacement of just one worker,
review a plan against the existing foundation first. It must leave the
control plane and worker 1 in place. The VM needs outbound access when it
first boots so cloud-init can fetch packages.

The intended full rebuild provisions the VMs and identities, initializes the
control plane, installs Calico, joins the workers, and registers the GitOps
repository with Argo CD. Those orchestration steps are pending.

For automated joins, have a control-plane bootstrap step generate an expiring
kubeadm token after the API is ready and publish the bootstrap data to a
dedicated Key Vault. Have each worker retrieve it at runtime with its Azure
managed identity after its cloud-init preparation is complete. Scope read
access to the bootstrap secret or a dedicated bootstrap vault. Keep the token
out of Terraform variables, state, stdout, cloud-init data, and Git. Pin the
cluster CA hash in the join configuration and retire the token after the
workers have joined. Generate a fresh token for a later replacement.

### Isolated worker replacement plan

The worker-replacement root uses the existing Austria VNet, subnet, and
control-plane VM. It creates worker 2, its NIC, its egress IP and NIC security
group, a dedicated enrollment Key Vault, and the role assignments and VM
extensions for enrollment. The worker's NIC security group denies inbound
internet traffic. The public IP provides package egress.

Before planning, boot the existing control plane and enable its
system-assigned managed identity. This adds an identity without granting
roles. The apply grants that identity access only to the dedicated vault,
and grants the new worker read access to that same vault. Ensure the Azure
operator can create role assignments and that Microsoft.KeyVault is
registered. Use a distinct globally unique vault name.

From Azure Cloud Shell, after bootstrapping Blob state, copy the two
worker-replacement examples to matching .tfvars and .tfbackend files at the
repository root. Edit them to use the state account, the vault name, and
your public SSH key. Use a distinct worker-replacement state key.

    export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
    terraform -chdir=worker-replacement init -backend-config=../worker-replacement.tfbackend
    terraform -chdir=worker-replacement plan -var-file=../worker-replacement.tfvars -out=worker.tfplan
    terraform -chdir=worker-replacement show worker.tfplan

Expect 10 additions, including a bootstrap extension on the existing control
plane. The control-plane VM, existing worker 1, and shared network are read
or left outside this state. Review the plan before applying and keep both
the existing control plane and new worker able to reach Azure services.

The publisher checks the existing private API endpoint and Kubernetes
readiness, validates any stored token against the live cluster, and generates
a 30-minute token when needed. The worker waits for cloud-init, retrieves the
secret using its VM identity, joins with CA pinning, and waits for Ready.
Keep the token value in Key Vault and the VM processes. The Terraform
configuration contains only the vault URL and other non-secret metadata.
If enrollment is interrupted until the token expires, review a new plan
that reruns both extensions. This is the existing-cluster path. A separate
full-rebuild root will be responsible for initializing a new cluster.
