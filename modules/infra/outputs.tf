output "bastion_public_ip" {
  value = yandex_compute_instance.bastion.network_interface[0].nat_ip_address
}

output "bastion_private_ip" {
  value = yandex_compute_instance.bastion.network_interface[0].ip_address
}

output "ingress_public_ip" {
  value = yandex_compute_instance.k8s-worker-ingress.network_interface[0].nat_ip_address
}

output "ingress_private_ip" {
  value = yandex_compute_instance.k8s-worker-ingress.network_interface[0].ip_address
}

output "master_private_ips" {
  value = yandex_compute_instance.k8s-master[*].network_interface[0].ip_address
}

output "worker_private_ips" {
  value = concat(
    [yandex_compute_instance.k8s-worker-ingress.network_interface[0].ip_address],
    yandex_compute_instance.k8s-worker[*].network_interface[0].ip_address
  )
}

output "monitoring_private_ip" {
  value = yandex_compute_instance.monitoring.network_interface[0].ip_address
}

output "network_id" {
  value = yandex_vpc_network.main.id
}

output "subnet_public_id" {
  value = yandex_vpc_subnet.main.id
}

output "subnet_private_id" {
  value = yandex_vpc_subnet.private.id
}

output "security_group_id" {
  value = yandex_vpc_security_group.main.id
}
