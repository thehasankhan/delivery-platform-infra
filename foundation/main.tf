terraform {
  backend "azurerm" {
    use_azuread_auth = true
    use_cli          = true
  }
}

variable "prefix" {
  description = "Installation-specific resource name prefix."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.prefix))
    error_message = "Use 3–31 lowercase letters, digits, or hyphens, starting with a letter."
  }
}

variable "regions" {
  description = "Locations and address spaces for the isolated CI and runtime networks."
  type = object({
    ci = object({
      location = string
      vnet     = string
      subnet   = string
    })
    runtime = object({
      location = string
      vnet     = string
      subnet   = string
    })
  })
}

variable "registry_name" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9]{5,50}$", var.registry_name))
    error_message = "Use 5–50 lowercase letters or digits for the registry name."
  }
}

variable "registry_sku" {
  type    = string
  default = "Standard"

  validation {
    condition     = contains(["Basic", "Standard", "Premium"], var.registry_sku)
    error_message = "Registry SKU must be Basic, Standard, or Premium."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}

resource "azurerm_resource_group" "region" {
  for_each = var.regions

  name     = "rg-${var.prefix}-${each.key}-${each.value.location}"
  location = each.value.location
  tags     = var.tags
}

resource "azurerm_virtual_network" "region" {
  for_each = var.regions

  name                = "vnet-${var.prefix}-${each.key}"
  location            = azurerm_resource_group.region[each.key].location
  resource_group_name = azurerm_resource_group.region[each.key].name
  address_space       = [each.value.vnet]
  tags                = var.tags
}

resource "azurerm_subnet" "region" {
  for_each = var.regions

  name                            = "snet-${each.key}"
  resource_group_name             = azurerm_resource_group.region[each.key].name
  virtual_network_name            = azurerm_virtual_network.region[each.key].name
  address_prefixes                = [each.value.subnet]
  default_outbound_access_enabled = false
}

resource "azurerm_container_registry" "images" {
  name                          = var.registry_name
  resource_group_name           = azurerm_resource_group.region["runtime"].name
  location                      = azurerm_resource_group.region["runtime"].location
  sku                           = var.registry_sku
  admin_enabled                 = false
  public_network_access_enabled = true
  tags                          = var.tags
}

output "subnet_ids" {
  value = { for role, subnet in azurerm_subnet.region : role => subnet.id }
}

output "resource_group_names" {
  value = { for role, group in azurerm_resource_group.region : role => group.name }
}

output "registry_id" {
  value = azurerm_container_registry.images.id
}

output "registry_login_server" {
  value = azurerm_container_registry.images.login_server
}
