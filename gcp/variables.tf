variable "project_id" {
  type        = string
  description = "GCP プロジェクトID(terraform.tfvars で指定)"
  default     = "your-gcp-project"
}

# ラベル用(terraform.tfvars で指定)
variable "owner" {
  type    = string
  default = "your-name"
}

variable "team" {
  type    = string
  default = "your-team"
}

variable "region" {
  type    = string
  default = "asia-northeast1"
}

variable "zone" {
  type    = string
  default = "asia-northeast1-a"
}

variable "vm_name" {
  type    = string
  default = "otel-dummy-vm"
}

variable "machine_type" {
  type    = string
  default = "e2-medium"
}

variable "disk_size_gb" {
  type    = number
  default = 50
}

variable "approval_port" {
  type    = number
  default = 3000
}

# 承認UIを許可する送信元。Elastic Cloud の egress IP は固定でないため既定は全開放。
# 認証は APPROVAL_TOKEN(server.py)で行う。絞る場合は自分のIP等を指定 (例: ["203.0.113.10/32"])
variable "approval_source_ranges" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

# 既定は作成日(2026-12-14)の1ヶ月後。指定する場合は小文字/数字/-/_ のみ (例: 2026-12-31)
variable "keep_until" {
  type    = string
  default = "2027-01-14"
}
