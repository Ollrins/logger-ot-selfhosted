include "root" {
  path = find_in_parent_folders("root.hcl")
}

locals {
  env_vars = read_terragrunt_config(find_in_parent_folders("env.hcl"))
}

terraform {
  source = "${get_parent_terragrunt_dir()}/modules/infra"
}

dependencies {
  paths = ["../iam"]
}

inputs = {
  admin_cidr     = get_env("ADMIN_CIDR", "192.0.2.1/32")
  cloud_id       = local.env_vars.locals.cloud_id
  folder_id      = local.env_vars.locals.folder_id
  zone           = local.env_vars.locals.zone
  ssh_user       = local.env_vars.locals.ssh_user
  ssh_public_key = local.env_vars.locals.ssh_public_key
  vm_image_id    = local.env_vars.locals.vm_image_id
}

