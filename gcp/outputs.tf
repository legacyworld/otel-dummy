output "instance_name" {
  value = google_compute_instance.vm.name
}

output "external_ip" {
  value = google_compute_instance.vm.network_interface[0].access_config[0].nat_ip
}

output "approval_ui_url" {
  value = "http://${google_compute_address.vm.address}:${var.approval_port}"
}

output "ssh_command" {
  value = "gcloud compute ssh ${google_compute_instance.vm.name} --zone ${var.zone} --project ${var.project_id} --tunnel-through-iap"
}

output "scp_env_command" {
  value = "gcloud compute scp .env ${google_compute_instance.vm.name}:/tmp/otel-dummy.env --zone ${var.zone} --project ${var.project_id} --tunnel-through-iap"
}
