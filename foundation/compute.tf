variable "virtual_machines" {
  description = "Linux VM names, region roles, and Azure sizes. An empty map deploys only the foundation."
  type = map(object({
    region             = string
    size               = string
    zone               = optional(string)
    private_ip_address = optional(string)
    prepare_kubernetes = optional(bool, false)
  }))
  default = {}

  validation {
    condition     = alltrue([for vm in values(var.virtual_machines) : contains(["ci", "runtime"], vm.region)])
    error_message = "Each VM must belong to either the ci or runtime network."
  }
}

variable "admin_ssh_public_key" {
  description = "OpenSSH public key for the VM administrator."
  type        = string
  default     = ""
}

resource "azurerm_network_interface" "vm" {
  for_each = var.virtual_machines

  name                = "nic-${var.prefix}-${each.key}"
  location            = azurerm_resource_group.region[each.value.region].location
  resource_group_name = azurerm_resource_group.region[each.value.region].name
  tags                = var.tags

  ip_configuration {
    name                          = "private"
    subnet_id                     = azurerm_subnet.region[each.value.region].id
    private_ip_address_allocation = each.value.private_ip_address == null ? "Dynamic" : "Static"
    private_ip_address            = each.value.private_ip_address
  }
}

resource "azurerm_linux_virtual_machine" "vm" {
  for_each = var.virtual_machines

  name                            = "${var.prefix}-${each.key}"
  location                        = azurerm_resource_group.region[each.value.region].location
  resource_group_name             = azurerm_resource_group.region[each.value.region].name
  size                            = each.value.size
  zone                            = each.value.zone
  admin_username                  = "labadmin"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.vm[each.key].id]
  tags                            = var.tags
  custom_data                     = each.value.prepare_kubernetes ? filebase64("${path.module}/../cloud-init/kubernetes-node.sh") : null

  admin_ssh_key {
    username   = "labadmin"
    public_key = var.admin_ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 64
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }
}

output "vm_private_ips" {
  value = { for name, nic in azurerm_network_interface.vm : name => nic.private_ip_address }
}
