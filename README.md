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
outbound and administration path before placing VMs in them. Jenkins, Kubernetes,
private inter-region connectivity, and public ingress are later stages. Argo CD
owns application deployments.
