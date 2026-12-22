# ==========================================
# Сетевая инфраструктура (ДВЕ подсети)
# ==========================================

locals {
  internal_cidrs = ["192.168.10.0/24", "192.168.20.0/24"]
}

resource "yandex_vpc_network" "main" {
  name = var.network_name
}

# Публичная подсеть (bastion, ingress)
resource "yandex_vpc_subnet" "main" {
  name           = "${var.network_name}-public-${var.zone}"
  zone           = var.zone
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = ["192.168.10.0/24"]
}

# Приватная подсеть (master, worker2, monitoring) + route table через бастион
resource "yandex_vpc_route_table" "nat" {
  name       = "nat-via-bastion"
  network_id = yandex_vpc_network.main.id

  static_route {
    destination_prefix = "0.0.0.0/0"
    next_hop_address   = yandex_compute_instance.bastion.network_interface[0].ip_address
  }
}

resource "yandex_vpc_subnet" "private" {
  name           = "${var.network_name}-private-${var.zone}"
  zone           = var.zone
  network_id     = yandex_vpc_network.main.id
  v4_cidr_blocks = ["192.168.20.0/24"]
  route_table_id = yandex_vpc_route_table.nat.id
}

# ==========================================
# Security Group (для обеих подсетей)
# ==========================================

resource "yandex_vpc_security_group" "main" {
  name        = var.sg_name
  description = "Internal traffic, ICMP, egress (all VMs)"
  network_id  = yandex_vpc_network.main.id

  ingress {
    protocol       = "ANY"
    description    = "All traffic between VMs in both subnets"
    v4_cidr_blocks = local.internal_cidrs
    from_port      = 0
    to_port        = 65535
  }

  ingress {
    protocol       = "ICMP"
    description    = "ICMP"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    protocol       = "ANY"
    description    = "Allow all egress"
    v4_cidr_blocks = ["0.0.0.0/0"]
    from_port      = 0
    to_port        = 65535
  }
}

resource "yandex_vpc_security_group" "bastion" {
  name       = "${var.sg_name}-bastion"
  network_id = yandex_vpc_network.main.id

  ingress {
    protocol       = "TCP"
    description    = "SSH (admin)"
    v4_cidr_blocks = [var.admin_cidr]
    port           = 22
  }
  ingress {
    protocol       = "TCP"
    description    = "Kubernetes API via bastion (admin)"
    v4_cidr_blocks = [var.admin_cidr]
    port           = 6443
  }
}

resource "yandex_vpc_security_group" "ingress" {
  name       = "${var.sg_name}-ingress"
  network_id = yandex_vpc_network.main.id

  ingress {
    protocol       = "TCP"
    description    = "HTTP"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 80
  }
  ingress {
    protocol       = "TCP"
    description    = "HTTPS"
    v4_cidr_blocks = ["0.0.0.0/0"]
    port           = 443
  }
}

# ==========================================
# Bastion-нода (публичная подсеть, публичный IP)
# ==========================================

resource "yandex_compute_instance" "bastion" {
  allow_stopping_for_update = true

  name        = "bastion-01"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = 2
    memory        = 2
    core_fraction = 20
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = 10
      type     = "network-hdd"
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.main.id
    nat                = true
    security_group_ids = [yandex_vpc_security_group.main.id, yandex_vpc_security_group.bastion.id]
  }

  scheduling_policy {
    preemptible = false # Важно: бастион не должен перезапускаться (иначе route table сломается)
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init-bastion.yaml", {
      hostname       = "bastion-01"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Master-нода (приватная подсеть, БЕЗ публичного IP)
# ==========================================

resource "yandex_compute_instance" "k8s-master" {
  allow_stopping_for_update = true

  count       = var.master_count
  name        = "k8s-master-0${count.index + 1}"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = var.master_cores
    memory        = var.master_memory
    core_fraction = var.core_fraction
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = var.disk_size
      type     = var.disk_type
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private.id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = false
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "k8s-master-0${count.index + 1}"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Worker 1 = Ingress-нода (публичная подсеть, публичный IP)
# ==========================================

resource "yandex_compute_instance" "k8s-worker-ingress" {
  allow_stopping_for_update = true

  name        = "k8s-worker-ingress-01"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = var.worker_cores
    memory        = var.worker_memory
    core_fraction = var.core_fraction
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = var.disk_size
      type     = var.disk_type
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.main.id
    nat                = true
    security_group_ids = [yandex_vpc_security_group.main.id, yandex_vpc_security_group.ingress.id]
  }

  scheduling_policy {
    preemptible = true
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "k8s-worker-ingress-01"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Worker 2+ (приватная подсеть, БЕЗ публичного IP)
# ==========================================

resource "yandex_compute_instance" "k8s-worker" {
  allow_stopping_for_update = true

  count       = var.worker_count - 1
  name        = "k8s-worker-0${count.index + 2}"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = var.worker_cores
    memory        = var.worker_memory
    core_fraction = var.core_fraction
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = var.disk_size
      type     = var.disk_type
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private.id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = true
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "k8s-worker-0${count.index + 2}"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}

# ==========================================
# Мониторинг-нода (приватная подсеть, БЕЗ публичного IP)
# ==========================================

resource "yandex_compute_instance" "monitoring" {
  allow_stopping_for_update = true

  name        = "monitoring-node-01"
  zone        = var.zone
  platform_id = "standard-v3"

  resources {
    cores         = 4
    memory        = 8
    core_fraction = 100
  }

  boot_disk {
    initialize_params {
      image_id = var.vm_image_id
      size     = 25
      type     = "network-ssd"
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.private.id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.main.id]
  }

  scheduling_policy {
    preemptible = false
  }

  metadata = {
    ssh-keys = "${var.ssh_user}:${file(var.ssh_public_key)}"
    user-data = templatefile("${path.module}/cloud-init.yaml", {
      hostname       = "monitoring-node-01"
      ssh_user       = var.ssh_user
      ssh_public_key = file(var.ssh_public_key)
      timezone       = var.timezone
    })
  }
}
