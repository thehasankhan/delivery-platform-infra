terraform {
  backend "azurerm" {
    use_azuread_auth = true
    use_cli          = true
  }
}

variable "resource_group_name" {
  type = string
}

variable "virtual_network_name" {
  type = string
}

variable "subnet_name" {
  type = string
}

variable "worker_name" {
  type = string
}

variable "vm_size" {
  type = string
}

variable "zone" {
  type = string
}

variable "admin_ssh_public_key" {
  type = string
}

data "azurerm_virtual_network" "target" {
  name                = var.virtual_network_name
  resource_group_name = var.resource_group_name
}

data "azurerm_subnet" "target" {
  name                 = var.subnet_name
  resource_group_name  = var.resource_group_name
  virtual_network_name = data.azurerm_virtual_network.target.name
}

resource "azurerm_public_ip" "egress" {
  name                = "${var.worker_name}-egress-ip"
  resource_group_name = var.resource_group_name
  location            = data.azurerm_virtual_network.target.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = [var.zone]
}

resource "azurerm_network_security_group" "worker" {
  name                = "${var.worker_name}-nsg"
  resource_group_name = var.resource_group_name
  location            = data.azurerm_virtual_network.target.location

  security_rule {
    name                       = "deny-internet-inbound"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_interface" "worker" {
  name                = "nic-${var.worker_name}"
  resource_group_name = var.resource_group_name
  location            = data.azurerm_virtual_network.target.location

  ip_configuration {
    name                          = "private"
    subnet_id                     = data.azurerm_subnet.target.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.egress.id
  }
}

resource "azurerm_network_interface_security_group_association" "worker" {
  network_interface_id      = azurerm_network_interface.worker.id
  network_security_group_id = azurerm_network_security_group.worker.id
}

resource "azurerm_linux_virtual_machine" "worker" {
  name                            = var.worker_name
  resource_group_name             = var.resource_group_name
  location                        = data.azurerm_virtual_network.target.location
  size                            = var.vm_size
  zone                            = var.zone
  admin_username                  = "labadmin"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.worker.id]
  custom_data                     = filebase64("${path.module}/../cloud-init/kubernetes-node.sh")

  depends_on = [azurerm_network_interface_security_group_association.worker]

  identity {
    type = "SystemAssigned"
  }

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

output "worker_private_ip" {
  value = azurerm_network_interface.worker.private_ip_address
}
