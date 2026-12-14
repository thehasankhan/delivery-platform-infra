variable "control_plane_vm_name" {
  type = string
}

variable "control_plane_endpoint" {
  type = string
}

variable "bootstrap_vault_name" {
  description = "Globally unique name of the dedicated worker enrollment vault."
  type        = string
}

data "azurerm_client_config" "current" {}

data "azurerm_virtual_machine" "control_plane" {
  name                = var.control_plane_vm_name
  resource_group_name = var.resource_group_name
}

resource "azurerm_key_vault" "enrollment" {
  name                       = var.bootstrap_vault_name
  location                   = data.azurerm_virtual_network.target.location
  resource_group_name        = var.resource_group_name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
}

resource "azurerm_role_assignment" "publisher" {
  scope                = azurerm_key_vault.enrollment.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = try(data.azurerm_virtual_machine.control_plane.identity[0].principal_id, "")

  lifecycle {
    precondition {
      condition     = try(length(data.azurerm_virtual_machine.control_plane.identity[0].principal_id) > 0, false)
      error_message = "Enable the existing control-plane VM's system-assigned managed identity before planning."
    }
  }
}

resource "azurerm_role_assignment" "reader" {
  scope                = azurerm_key_vault.enrollment.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_linux_virtual_machine.worker.identity[0].principal_id
}

locals {
  enrollment_config = base64encode(jsonencode({
    endpoint    = var.control_plane_endpoint
    vault_uri   = azurerm_key_vault.enrollment.vault_uri
    secret_name = "kubeadm-worker-enrollment"
    worker_name = var.worker_name
  }))
  enrollment_program = file("${path.module}/../kubeadm/worker-enrollment.py")
  enrollment_operations = {
    publish = data.azurerm_virtual_machine.control_plane.id
    join    = azurerm_linux_virtual_machine.worker.id
  }
  enrollment_scripts = {
    for operation in keys(local.enrollment_operations) : operation => base64gzip(
      "#!/bin/bash\nset -euo pipefail\npython3 - '${operation}' '${local.enrollment_config}' <<'PYTHON'\n${local.enrollment_program}\nPYTHON\n"
    )
  }
}

resource "azurerm_virtual_machine_extension" "publish" {
  name                 = "clinic-kubeadm-token"
  virtual_machine_id   = local.enrollment_operations.publish
  publisher            = "Microsoft.Azure.Extensions"
  type                 = "CustomScript"
  type_handler_version = "2.1"
  protected_settings   = jsonencode({ script = local.enrollment_scripts.publish })

  depends_on = [azurerm_role_assignment.publisher]

  lifecycle {
    replace_triggered_by = [azurerm_linux_virtual_machine.worker]
  }
}

resource "azurerm_virtual_machine_extension" "join" {
  name                 = "clinic-kubeadm-join"
  virtual_machine_id   = local.enrollment_operations.join
  publisher            = "Microsoft.Azure.Extensions"
  type                 = "CustomScript"
  type_handler_version = "2.1"
  protected_settings   = jsonencode({ script = local.enrollment_scripts.join })

  depends_on = [azurerm_role_assignment.reader, azurerm_virtual_machine_extension.publish]
}
